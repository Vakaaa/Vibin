const {mkdir,open,unlink}=require('node:fs/promises');
const {randomUUID}=require('node:crypto');
const {join}=require('node:path');
const {root,docker,dumpDatabase,manifest,verifyBundle}=require('./lib/backup.cjs');

async function main(){
  const directory=join(root,'.backups',new Date().toISOString().replaceAll(':','-')+'-'+randomUUID());
  await mkdir(join(root,'.backups'),{recursive:true,mode:0o700});
  const lockPath=join(root,'.backups','backup.lock');
  const lock=await open(lockPath,'wx',0o600);let running=false;
  try{
    running=(await docker(['compose','ps','--status','running','--services'])).split(/\s+/).includes('api');
    await mkdir(join(directory,'avatars'),{recursive:true,mode:0o700});
    if(running){console.log('Temporarily stopping the local Compose API for a consistent database/avatar backup');await docker(['compose','--profile','app','stop','api']);}
    await dumpDatabase('db','vibin',join(directory,'database.dump'));
    // docker cp also works with the stopped container and its mounted volume.
    await docker(['compose','cp','api:/app/uploads/.',join(directory,'avatars')]);
    const data=await manifest(directory);await verifyBundle(directory);
    console.log(JSON.stringify({backup:directory,avatars:data.avatars.length,checksums:'verified',encrypted:false,secrets:'save AUTH_SECRET separately'}));
  }finally{try{if(running)await docker(['compose','--profile','app','up','-d','--no-deps','--wait','api']);}finally{await lock.close();await unlink(lockPath);}}
}
void main().catch(error=>{console.error(error.message);process.exitCode=1;});
