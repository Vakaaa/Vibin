import { BeforeApplicationShutdown, Inject, Injectable, Logger } from '@nestjs/common';
import { Server as HttpServer } from 'node:http';
import { randomUUID } from 'node:crypto';
import { Namespace, Server, Socket } from 'socket.io';
import { APP_CONFIG, AppConfig } from '../config/environment';
import { DatabaseService } from '../database/database.service';
import { AccountsService } from '../accounts/accounts.service';
import { RateLimitService } from '../accounts/rate-limit.service';
import { digest } from '../accounts/crypto';

interface SessionData { userId: string; sessionId: string; accessHash: string }
@Injectable()
export class RealtimeService implements BeforeApplicationShutdown {
  private readonly logger=new Logger(RealtimeService.name);
  private io?: Server;
  private namespace?: Namespace;
  private timer?: NodeJS.Timeout;
  private checking?: Promise<void>;
  constructor(private readonly db: DatabaseService,private readonly accounts: AccountsService,
    private readonly limits: RateLimitService,@Inject(APP_CONFIG) private readonly config: AppConfig) {}

  attach(server: HttpServer): void {
    this.io=new Server(server,{path:'/socket.io',serveClient:false,maxHttpBufferSize:16384,
      cors:{origin:this.config.corsOrigins.length?this.config.corsOrigins:false},
      allowRequest:(req,done)=>done(null,!req.headers.origin || this.config.corsOrigins.includes(req.headers.origin)),
      // Recovery deliberately goes through REST and current permissions. Never
      // replay a cached private packet after a session/block state has changed.
      connectionStateRecovery:undefined});
    this.io.use((_socket,next)=>next(new Error('Namespace unavailable')));
    this.namespace=this.io.of('/realtime');
    this.namespace.use((socket,next)=>{
      void (async()=>{
        const access=socket.handshake.auth?.accessToken;
        socket.handshake.auth={};
        if(typeof access!=='string' || !/^[A-Za-z0-9_-]{43}$/.test(access)) throw new Error();
        const principal=await this.accounts.authenticate(`Bearer ${access}`);
        await this.limits.consume('realtime-connect',principal.userId,30,60);
        socket.data={...principal,accessHash:digest(access)} satisfies SessionData;
      })().then(()=>next(),()=>{
        const error=Object.assign(new Error('Connection not authorized'),{data:{code:'UNAUTHORIZED'}});next(error);
      });
    });
    this.namespace.on('connection',socket=>{
      const peers=[...this.namespace!.sockets.values()].filter(s=>s.data.userId===socket.data.userId);
      if(peers.length>5) {socket.disconnect(true);return;}
      // There are no client-side mutation or arbitrary room subscription APIs.
      socket.onAny(()=>socket.disconnect(true));
    });
    this.timer=setInterval(()=>{void this.revalidate();},5000);this.timer.unref();
  }
  private async authorized(socket: Socket,conversationId?: string,stateOnly=false): Promise<boolean> {
    const data=socket.data as SessionData;
    const [row]=await (await this.db.connection()).query(`SELECT 1 FROM vibin.auth_sessions s
      WHERE s.id=$1 AND s.user_id=$2 AND s.access_hash=$3 AND s.revoked_at IS NULL
      AND s.access_expires_at>clock_timestamp() AND s.refresh_expires_at>clock_timestamp()
      ${conversationId ? `AND EXISTS(SELECT 1 FROM vibin.conversation_members cm JOIN vibin.conversations c ON c.id=cm.conversation_id
        WHERE cm.user_id=s.user_id AND cm.conversation_id=$4 ${stateOnly?'':`AND NOT EXISTS(SELECT 1 FROM vibin.blocks b
          WHERE (b.blocker_id=c.user_a AND b.blocked_id=c.user_b) OR (b.blocker_id=c.user_b AND b.blocked_id=c.user_a))
          AND NOT EXISTS(SELECT 1 FROM vibin.users u WHERE u.id IN (c.user_a,c.user_b) AND u.deleted_at IS NOT NULL)`})` : ''}`,
    conversationId?[data.sessionId,data.userId,data.accessHash,conversationId]:[data.sessionId,data.userId,data.accessHash]);
    return !!row;
  }
  async revalidate(): Promise<void> {
    if(this.checking) return this.checking;
    this.checking=(async()=>{
      for(const socket of this.namespace?.sockets.values()??[]) {
        try {if(!await this.authorized(socket)) socket.disconnect(true);} catch {socket.disconnect(true);}
      }
    })().finally(()=>{this.checking=undefined;});
    return this.checking;
  }
  async publish(conversationId: string,event: 'message.created'|'conversation.read'|'conversation.updated',
    data: object,onlyUser?: string,eventId: string=randomUUID(),occurredAt=new Date().toISOString()): Promise<void> {
    // Called only after commit. Failure here cannot undo a stored message; the
    // client recovers via REST. No tokens or message text enter error logs.
    try {
      for(const socket of this.namespace?.sockets.values()??[]) {
        if(onlyUser && socket.data.userId!==onlyUser) continue;
        if(!await this.authorized(socket)) {socket.disconnect(true);continue;}
        if(await this.authorized(socket,conversationId,event==='conversation.updated') && socket.connected) {
          socket.emit(event,{eventId,version:1,occurredAt,data});
        }
      }
    } catch {this.logger.warn('Realtime delivery failed; REST recovery remains available');}
  }
  disconnectUser(userId:string):void {for(const socket of this.namespace?.sockets.values()??[])if(socket.data.userId===userId)socket.disconnect(true);}
  async publishInvitation(userId:string,id:string,expectedStatus:string,eventId:string,occurredAt:string):Promise<void>{
    for(const socket of this.namespace?.sockets.values()??[]){
      if(socket.data.userId!==userId)continue;
      if(!await this.authorized(socket)){socket.disconnect(true);continue;}
      const [row]=await (await this.db.connection()).query(`SELECT i.status,i.conversation_id FROM vibin.invitations i
        JOIN vibin.users a ON a.id=i.sender_id AND a.deleted_at IS NULL JOIN vibin.users b ON b.id=i.recipient_id AND b.deleted_at IS NULL
        WHERE i.id=$1 AND $2 IN (i.sender_id,i.recipient_id) AND i.status=$3 AND (i.status<>'pending' OR i.expires_at>clock_timestamp())
        AND NOT EXISTS(SELECT 1 FROM vibin.blocks x WHERE (x.blocker_id=i.sender_id AND x.blocked_id=i.recipient_id)
          OR (x.blocker_id=i.recipient_id AND x.blocked_id=i.sender_id))`,[id,userId,expectedStatus]);
      if(row && socket.connected)socket.emit(row.status==='pending'?'invitation.created':'invitation.updated',{
        eventId,version:1,occurredAt,data:row.status==='pending'?{invitationId:id}:{invitationId:id,status:row.status,conversationId:row.conversation_id}});
    }
  }
  async beforeApplicationShutdown(): Promise<void> {
    if(this.timer) clearInterval(this.timer);
    await this.checking;
    if(this.io) await new Promise<void>(resolve=>{this.io!.close(()=>resolve());});
  }
}
