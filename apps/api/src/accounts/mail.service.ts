import { Inject, Injectable, OnApplicationShutdown, OnModuleInit } from '@nestjs/common';
import nodemailer from 'nodemailer';
import { APP_CONFIG, AppConfig } from '../config/environment';
import { DatabaseService } from '../database/database.service';
import { decryptMail } from './crypto';

@Injectable()
export class MailService implements OnModuleInit, OnApplicationShutdown {
  private timer?: NodeJS.Timeout;
  private running?: Promise<void>;
  private readonly transport;
  constructor(private readonly db: DatabaseService, @Inject(APP_CONFIG) private readonly config: AppConfig) {
    this.transport = nodemailer.createTransport({
      host: config.smtpHost, port: config.smtpPort, secure: config.smtpSecure,
      requireTLS: config.nodeEnv === 'production',
      ...(config.smtpUser ? { auth: { user: config.smtpUser, pass: config.smtpPassword } } : {}),
      connectionTimeout: 5000, greetingTimeout: 5000, socketTimeout: 5000,
      disableFileAccess: true, disableUrlAccess: true,
    });
  }
  onModuleInit(): void {
    if (this.config.mailWorkerEnabled) {
      this.timer = setInterval(() => { void this.flush().catch(() => undefined); }, 2000);
      this.timer.unref();
    }
  }
  async flush(): Promise<void> {
    if (this.running) return this.running;
    this.running = this.process().finally(() => { this.running = undefined; });
    return this.running;
  }
  private async process(): Promise<void> {
    const source = await this.db.connection();
    await source.query(`UPDATE vibin.mail_jobs SET status='expired',payload=NULL,lease_until=NULL
      WHERE expires_at<=now() AND payload IS NOT NULL`);
    await source.query("DELETE FROM vibin.auth_rate_limits WHERE expires_at<now()-interval '1 day'");
    await source.query('DELETE FROM vibin.used_refresh_tokens WHERE expires_at<now()');
    const jobs = await source.query(`WITH candidates AS (
      SELECT id FROM vibin.mail_jobs WHERE expires_at>now() AND attempts<5 AND
      ((status='pending' AND next_attempt_at<=now()) OR (status='processing' AND lease_until<now()))
      ORDER BY created_at LIMIT 5 FOR UPDATE SKIP LOCKED
    ), claimed AS (
      UPDATE vibin.mail_jobs j SET status='processing',attempts=attempts+1,lease_until=now()+interval '60 seconds'
      FROM candidates c WHERE j.id=c.id RETURNING j.*
    ) SELECT * FROM claimed`);
    for (const job of jobs) {
      try {
        const [current] = await source.query("SELECT 1 FROM vibin.mail_jobs WHERE id=$1 AND status='processing' AND payload IS NOT NULL AND expires_at>now()", [job.id]);
        if (!current) continue;
        const mail = decryptMail(this.config.authSecret, job.payload);
        await this.transport.sendMail({
          from: this.config.mailFrom, to: mail.to,
          subject: mail.purpose === 'verify' ? 'Vibin: подтвердите почту' : 'Vibin: восстановление пароля',
          text: `Ваш код: ${mail.code}\nКод действует 10 минут. Если вы не запрашивали его, проигнорируйте письмо.`,
          messageId: `<${job.id}@vibin.local>`,
        });
        await source.query(`UPDATE vibin.mail_jobs SET status='sent',payload=NULL,lease_until=NULL
          WHERE id=$1 AND attempts=$2 AND status='processing'`, [job.id, job.attempts]);
      } catch {
        await source.query(`UPDATE vibin.mail_jobs SET status=CASE WHEN attempts>=5 THEN 'failed' ELSE 'pending' END,
          payload=CASE WHEN attempts>=5 THEN NULL ELSE payload END,lease_until=NULL,
          next_attempt_at=now()+($3*interval '1 second') WHERE id=$1 AND attempts=$2 AND status='processing'`,
        [job.id, job.attempts, 10 * 2 ** job.attempts]);
      }
    }
  }
  async onApplicationShutdown(): Promise<void> {
    if (this.timer) clearInterval(this.timer);
    await this.running?.catch(() => undefined);
    this.transport.close();
  }
}
