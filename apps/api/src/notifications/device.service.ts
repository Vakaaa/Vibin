import { Inject, Injectable } from '@nestjs/common';
import { createCipheriv, createDecipheriv, createHash, randomBytes, randomUUID } from 'node:crypto';
import { APP_CONFIG, AppConfig } from '../config/environment';
import { DatabaseService } from '../database/database.service';
import { Principal } from '../accounts/accounts.service';
import { secretDigest } from '../accounts/crypto';
import { lockActiveUser } from '../common/active-user';
import { apiError } from '../common/api-error';
import { DeviceDto, DeviceInputDto } from './device.dto';

@Injectable()
export class DeviceService {
  constructor(private readonly db:DatabaseService,@Inject(APP_CONFIG) private readonly config:AppConfig){}
  private key():Buffer{return createHash('sha256').update('push-token:'+this.config.authSecret).digest();}
  private seal(token:string):string {
    const iv=randomBytes(12),cipher=createCipheriv('aes-256-gcm',this.key(),iv);
    const encrypted=Buffer.concat([cipher.update(token,'utf8'),cipher.final()]);
    return [iv,cipher.getAuthTag(),encrypted].map(b=>b.toString('base64')).join('.');
  }
  unseal(value:string):string {
    const [iv,tag,body]=value.split('.').map(v=>Buffer.from(v,'base64'));
    if(!iv||!tag||!body)throw new Error('Invalid encrypted push token');
    const cipher=createDecipheriv('aes-256-gcm',this.key(),iv);cipher.setAuthTag(tag);
    return Buffer.concat([cipher.update(body),cipher.final()]).toString('utf8');
  }
  async register(principal:Principal,id:string,dto:DeviceInputDto):Promise<DeviceDto>{
    try{return await (await this.db.connection()).transaction(async tx=>{
      await lockActiveUser(tx,principal.userId);
      const [session]=await tx.query(`SELECT id FROM vibin.auth_sessions WHERE id=$1 AND user_id=$2 AND revoked_at IS NULL
        AND refresh_expires_at>clock_timestamp() FOR UPDATE`,[principal.sessionId,principal.userId]);
      if(!session)throw apiError(401,'UNAUTHORIZED','Session is unavailable');
      const [existing]=await tx.query('SELECT * FROM vibin.devices WHERE installation_id=$1 FOR UPDATE',[id]);
      if(existing && existing.user_id!==principal.userId)throw apiError(409,'DEVICE_CONFLICT','Registration is already in use');
      const hash=secretDigest(this.config.authSecret,'push:'+dto.pushToken);
      const [duplicate]=await tx.query('SELECT 1 FROM vibin.devices WHERE token_hash=$1 AND installation_id<>$2',[hash,id]);
      if(duplicate)throw apiError(409,'DEVICE_CONFLICT','Registration is already in use');
      const unchanged=existing && existing.token_hash===hash && existing.session_id===principal.sessionId && existing.platform===dto.platform;
      if(!existing){const [count]=await tx.query('SELECT count(*)::int AS n FROM vibin.devices WHERE user_id=$1',[principal.userId]);
        if(count.n>=5)throw apiError(409,'DEVICE_LIMIT_REACHED','Remove an old device first');}
      const [row]=await tx.query(`INSERT INTO vibin.devices(installation_id,user_id,session_id,platform,token_hash,token_cipher,generation)
        VALUES($1,$2,$3,$4,$5,$6,$7) ON CONFLICT(installation_id) DO UPDATE SET session_id=$3,platform=$4,token_hash=$5,
        token_cipher=$6,generation=$7,updated_at=CASE WHEN $8 THEN vibin.devices.updated_at ELSE clock_timestamp() END
        WHERE vibin.devices.user_id=$2 RETURNING updated_at`,[id,principal.userId,principal.sessionId,dto.platform,hash,unchanged?existing.token_cipher:this.seal(dto.pushToken),unchanged?existing.generation:randomUUID(),!!unchanged]);
      if(!row)throw apiError(409,'DEVICE_CONFLICT','Registration is already in use');
      return {installationId:id,platform:dto.platform,updatedAt:row.updated_at.toISOString()};
    });}catch(error){if((error as {code?:string}).code==='23505')throw apiError(409,'DEVICE_CONFLICT','Registration is already in use');throw error;}
  }
  async remove(principal:Principal,id:string):Promise<void>{
    await (await this.db.connection()).transaction(async tx=>{
      await lockActiveUser(tx,principal.userId);
      // DELETE deliberately reveals no information about another owner's ID.
      await tx.query('DELETE FROM vibin.devices WHERE installation_id=$1 AND user_id=$2',[id,principal.userId]);
    });
  }
}
