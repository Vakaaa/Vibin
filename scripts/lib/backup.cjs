const {spawn}=require('node:child_process');
const {createReadStream,createWriteStream}=require('node:fs');
const {mkdir,readFile,writeFile,readdir,lstat,copyFile}=require('node:fs/promises');
const {pipeline}=require('node:stream/promises');
const {createHash}=require('node:crypto');
const {resolve,join}=require('node:path');
const root=resolve(__dirname,'../..');
const avatarName=/^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}\.webp$/;

// Binary dump data never passes through shell redirection or text conversion.
async function docker(args,{inputFile,outputFile}={}){
  const child=spawn('docker',args,{cwd:root,shell:false,windowsHide:true,stdio:['pipe','pipe','pipe']});
  let output='',stderr='';
  child.stderr.on('data',b=>{if(stderr.length<16000)stderr+=b.toString();});
  const complete=new Promise((resolve,reject)=>{child.once('error',reject);child.once('close',code=>code===0?resolve():reject(new Error(`Docker command failed (docker ${args.join(' ')}): ${stderr.trim().slice(-2000)||'no stderr'}`)));});
  const work=[complete];
  if(inputFile)work.push(pipeline(createReadStream(inputFile),child.stdin));else child.stdin.end();
  if(outputFile)work.push(pipeline(child.stdout,createWriteStream(outputFile,{flags:'wx',mode:0o600})));
  else child.stdout.on('data',b=>{if(output.length<1024*1024)output+=b.toString();});
  const timer=setTimeout(()=>child.kill(),120000);timer.unref();
  try{await Promise.all(work);return output.trim();}catch(error){child.kill();await Promise.allSettled(work);throw error;}finally{clearTimeout(timer);}
}
function databaseArgs(service,database){
  if(!['db','db-test'].includes(service) || !/^(vibin|vibin_it_[a-f0-9]{32}|vibin_restore_[a-f0-9]{32})$/.test(database))throw new Error('Only managed local databases are allowed');
  return ['compose','exec','-T',service];
}
async function dumpDatabase(service,database,file){
  await docker([...databaseArgs(service,database),'pg_dump','-U',service==='db'?'vibin':'vibin_test','-d',database,'--format=custom','--no-owner','--no-acl'],{outputFile:file});
}
async function restoreDatabase(service,database,file){
  if(!/^vibin_restore_[a-f0-9]{32}$/.test(database))throw new Error('Restore requires a newly created disposable database');
  await docker([...databaseArgs(service,database),'pg_restore','-U',service==='db'?'vibin':'vibin_test','-d',database,'--exit-on-error','--single-transaction','--no-owner','--no-acl'],{inputFile:file});
}
async function fingerprint(path){
  const stat=await lstat(path);if(!stat.isFile() || stat.isSymbolicLink())throw new Error('Backup entry must be a regular file');
  const hash=createHash('sha256');for await(const part of createReadStream(path))hash.update(part);
  return {sha256:hash.digest('hex'),size:stat.size};
}
async function manifest(directory){
  const avatars=[];
  for(const entry of await readdir(join(directory,'avatars'),{withFileTypes:true})){
    if(!entry.isFile() || !avatarName.test(entry.name))throw new Error('Unexpected avatar entry');
    avatars.push({name:entry.name,...await fingerprint(join(directory,'avatars',entry.name))});
  }
  avatars.sort((a,b)=>a.name.localeCompare(b.name));
  const data={format:1,createdAt:new Date().toISOString(),backendVersion:require('../../package.json').version,
    database:await fingerprint(join(directory,'database.dump')),avatars};
  await writeFile(join(directory,'manifest.json'),JSON.stringify(data,null,2)+'\n',{flag:'wx',mode:0o600});return data;
}
async function verifyBundle(directory){
  const base=resolve(directory),data=JSON.parse(await readFile(join(base,'manifest.json'),'utf8'));
  if(data.format!==1 || !Array.isArray(data.avatars) || new Set(data.avatars.map(a=>a.name)).size!==data.avatars.length)throw new Error('Invalid backup manifest');
  const dir=await lstat(join(base,'avatars'));if(!dir.isDirectory()||dir.isSymbolicLink())throw new Error('Invalid avatar directory');
  async function verify(path,expected){const actual=await fingerprint(path);if(actual.sha256!==expected?.sha256 || actual.size!==expected?.size)throw new Error('Backup checksum mismatch');}
  await verify(join(base,'database.dump'),data.database);
  for(const entry of data.avatars){if(!avatarName.test(entry.name))throw new Error('Unsafe avatar filename');await verify(join(base,'avatars',entry.name),entry);}
  return data;
}
async function copyAvatars(source,target){
  await mkdir(target,{recursive:true});
  for(const name of await readdir(source)){
    if(!avatarName.test(name))throw new Error('Unexpected avatar filename');
    await fingerprint(join(source,name));await copyFile(join(source,name),join(target,name),1);
  }
}
module.exports={root,docker,dumpDatabase,restoreDatabase,manifest,verifyBundle,copyAvatars};
