const assert=require('node:assert/strict');
const {randomUUID}=require('node:crypto');
const {mkdtemp,rm}=require('node:fs/promises');
const {join,resolve,relative,isAbsolute}=require('node:path');
const {tmpdir}=require('node:os');
const {Client}=require('pg');
const request=require('supertest');
const {verifyBundle,restoreDatabase,copyAvatars}=require('./lib/backup.cjs');
const {createApp}=require('../dist/app');
const {parseEnvironment}=require('../dist/config/environment');
require('dotenv').config({quiet:true});

async function main(){
  const directory=process.argv[2];if(!directory)throw new Error('Usage: npm run restore:check -- .backups/<backup-directory>');
  // Only restore trusted backups you created: pg_restore executes SQL from the source.
  const data=await verifyBundle(directory),name='vibin_restore_'+randomUUID().replaceAll('-','');
  const connection='postgresql://vibin:vibin_local_only@127.0.0.1:55432/vibin';
  const admin=new Client({connectionString:connection,connectionTimeoutMillis:5000});await admin.connect();
  const temporary=await mkdtemp(join(tmpdir(),'vibin-restore-'));let created=false,restored,app;
  try{
    await admin.query(`CREATE DATABASE "${name}" TEMPLATE template0`);created=true;
    await restoreDatabase('db',name,join(resolve(directory),'database.dump'));
    await copyAvatars(join(resolve(directory),'avatars'),join(temporary,'avatars'));
    const url=new URL(connection);url.pathname='/'+name;
    restored=new Client({connectionString:url.toString()});await restored.connect();
    const profiles=await restored.query('SELECT avatar_key FROM vibin.profiles WHERE avatar_key IS NOT NULL');
    assert.ok(profiles.rows.every(r=>data.avatars.some(a=>a.name===r.avatar_key)),'All referenced avatars must be backed up');
    app=await createApp(parseEnvironment({NODE_ENV:'test',DATABASE_URL:url.toString(),AUTH_SECRET:process.env.AUTH_SECRET,
      AVATAR_DIRECTORY:join(temporary,'avatars'),MAIL_WORKER_ENABLED:'false',NOTIFICATION_WORKER_ENABLED:'false',PUSH_PROVIDER:'disabled'}),false);
    await app.init();await request(app.getHttpServer()).get('/health/ready').expect(200);
    const {rows:[spatial]}=await restored.query('SELECT public.PostGIS_Version() AS version');
    console.log(JSON.stringify({restore:'passed',isolatedDatabase:true,sourceUnchanged:true,avatars:profiles.rowCount,postgis:spatial.version,workers:'disabled'}));
  }finally{
    await app?.close();await restored?.end();if(created)await admin.query(`DROP DATABASE "${name}" WITH (FORCE)`);await admin.end();
    const rel=relative(resolve(tmpdir()),resolve(temporary));if(!rel.startsWith('..')&&!isAbsolute(rel)&&rel.startsWith('vibin-restore-'))await rm(temporary,{recursive:true,force:true});
  }
}
void main().catch(error=>{console.error(error.message);process.exitCode=1;});
