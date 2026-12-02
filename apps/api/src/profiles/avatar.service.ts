import { Inject, Injectable } from '@nestjs/common';
import { randomUUID } from 'node:crypto';
import { mkdir, readFile, unlink, writeFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import sharp from 'sharp';
import { APP_CONFIG, AppConfig } from '../config/environment';
import { DatabaseService } from '../database/database.service';
import { apiError } from '../common/api-error';
import { ProfilesService } from './profiles.service';
import { lockActiveUser } from '../common/active-user';

@Injectable()
export class AvatarService {
  constructor(private readonly db: DatabaseService, private readonly profiles: ProfilesService,
    @Inject(APP_CONFIG) private readonly config: AppConfig) {}
  private path(key: string): string {
    if (!/^[a-f0-9-]{36}\.webp$/.test(key)) throw apiError(404, 'RESOURCE_NOT_FOUND', 'Avatar not found');
    return resolve(this.config.avatarDirectory, key);
  }
  async save(userId: string, file?: Express.Multer.File): Promise<{ avatarUrl: string }> {
    if (!file) throw apiError(400, 'VALIDATION_ERROR', 'Avatar file is required');
    if (!['image/jpeg', 'image/png', 'image/webp'].includes(file.mimetype)) throw apiError(415, 'UNSUPPORTED_MEDIA_TYPE', 'Use JPEG, PNG or WebP');
    let output: Buffer;
    try {
      const input = sharp(file.buffer, { limitInputPixels: 16000000, animated: false });
      const metadata = await input.metadata();
      if (!['jpeg','png','webp'].includes(metadata.format ?? '') || (metadata.pages ?? 1) > 1) throw new Error();
      output = await input.rotate().resize(512, 512, { fit: 'inside', withoutEnlargement: true }).webp({ quality: 85 }).toBuffer();
    } catch { throw apiError(415, 'UNSUPPORTED_MEDIA_TYPE', 'Invalid or unsupported image'); }
    const key = `${randomUUID()}.webp`;
    await mkdir(resolve(this.config.avatarDirectory), { recursive: true });
    await writeFile(this.path(key), output, { flag: 'wx' });
    let oldKey: string | null;
    try {
      const source = await this.db.connection();
      oldKey = await source.transaction(async (tx) => {
        await lockActiveUser(tx,userId);
        const [profile] = await tx.query('SELECT avatar_key FROM vibin.profiles WHERE user_id=$1 FOR UPDATE', [userId]);
        if (!profile) throw apiError(404, 'RESOURCE_NOT_FOUND', 'Profile not found');
        await tx.query('UPDATE vibin.profiles SET avatar_key=$2,updated_at=now() WHERE user_id=$1', [userId, key]);
        return profile.avatar_key;
      });
    } catch (error) { await unlink(this.path(key)).catch(() => undefined); throw error; }
    if (oldKey) await unlink(this.path(oldKey)).catch(() => undefined);
    return { avatarUrl: this.profiles.avatarUrl(key) };
  }
  async remove(userId: string): Promise<void> {
    const source = await this.db.connection();
    const key = await source.transaction(async (tx) => {
      await lockActiveUser(tx,userId);
      const [profile] = await tx.query('SELECT avatar_key FROM vibin.profiles WHERE user_id=$1 FOR UPDATE', [userId]);
      await tx.query('UPDATE vibin.profiles SET avatar_key=NULL,updated_at=now() WHERE user_id=$1', [userId]);
      return profile?.avatar_key;
    });
    if (key) await unlink(this.path(key)).catch(() => undefined);
  }
  async read(key: string): Promise<Buffer> {
    const path = this.path(key);
    const source = await this.db.connection();
    const [profile] = await source.query('SELECT 1 FROM vibin.profiles WHERE avatar_key=$1', [key]);
    if (!profile) throw apiError(404, 'RESOURCE_NOT_FOUND', 'Avatar not found');
    try { return await readFile(path); }
    catch { throw apiError(404, 'RESOURCE_NOT_FOUND', 'Avatar not found'); }
  }
  async eraseFile(key:string):Promise<void>{
    try{await unlink(this.path(key));}catch(error){if((error as NodeJS.ErrnoException).code!=='ENOENT')throw error;}
  }
}
