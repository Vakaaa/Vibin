import { randomUUID } from 'node:crypto';
import { EntityManager } from 'typeorm';

interface Event {
  recipient:string;actor:string;kind:'invitation_received'|'invitation_accepted'|'invitation_updated'|'message_received';
  invitationId?:string;conversationId?:string;messageId?:string;status?:string;expiresAt:string;
}
// Call only inside the business transaction. IDs, never message text/profile/coordinates.
async function enqueue(tx:EntityManager,eventId:string,e:Event,channel:'socket'|'push'):Promise<void>{
  const devices=channel==='push'?await tx.query(`SELECT d.* FROM vibin.devices d JOIN vibin.auth_sessions s ON s.id=d.session_id
    WHERE d.user_id=$1 AND s.user_id=d.user_id AND s.revoked_at IS NULL AND s.refresh_expires_at>clock_timestamp()`,[e.recipient]):[null];
  for(const d of devices)await tx.query(`INSERT INTO vibin.notification_jobs(id,event_id,recipient_id,actor_id,channel,kind,invitation_id,
    conversation_id,message_id,invitation_status,installation_id,device_generation,expires_at) VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13)
    ON CONFLICT DO NOTHING`,[randomUUID(),eventId,e.recipient,e.actor,channel,e.kind,e.invitationId??null,e.conversationId??null,e.messageId??null,e.status??null,d?.installation_id??null,d?.generation??null,e.expiresAt]);
}
export async function invitationNotifications(tx:EntityManager,i:{id:string;sender:{userId:string};recipient:{userId:string};status:string;expiresAt:string;conversationId:string|null}):Promise<void>{
  const [clock]=await tx.query("SELECT clock_timestamp()+interval '1 day' AS expiry");
  const expiresAt=i.status==='pending'?i.expiresAt:clock.expiry.toISOString(),id=randomUUID();
  const kind=i.status==='pending'?'invitation_received':i.status==='accepted'?'invitation_accepted':'invitation_updated';
  const common={kind,invitationId:i.id,conversationId:i.conversationId??undefined,status:i.status,expiresAt} as const;
  for(const [recipient,actor] of [[i.sender.userId,i.recipient.userId],[i.recipient.userId,i.sender.userId]])
    await enqueue(tx,id,{...common,recipient:recipient!,actor:actor!},'socket');
  if(i.status==='pending' || i.status==='accepted')await enqueue(tx,id,{...common,
    recipient:i.status==='pending'?i.recipient.userId:i.sender.userId,actor:i.status==='pending'?i.sender.userId:i.recipient.userId},'push');
}
export async function messageNotification(tx:EntityManager,actor:string,recipient:string,conversationId:string,messageId:string):Promise<void>{
  const [clock]=await tx.query("SELECT clock_timestamp()+interval '1 day' AS expiry");
  await enqueue(tx,randomUUID(),{actor,recipient,conversationId,messageId,kind:'message_received',expiresAt:clock.expiry.toISOString()},'push');
}
