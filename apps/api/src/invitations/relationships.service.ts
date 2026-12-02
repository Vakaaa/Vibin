import { Injectable } from '@nestjs/common';
import { EntityManager } from 'typeorm';

export interface Relationship {
  invitationState: 'none' | 'incoming_pending' | 'outgoing_pending' | 'connected' | 'cooldown';
  invitationId: string | null; conversationId: string | null;
}
@Injectable()
export class RelationshipsService {
  async states(tx: EntityManager, userId: string, targets: string[]): Promise<Map<string, Relationship>> {
    if (!targets.length) return new Map();
    const rows = await tx.query(`SELECT t.id,c.id AS conversation_id,i.id AS invitation_id,i.sender_id,
      i.status='pending' AND i.expires_at>statement_timestamp() AS pending,
      i.retry_after>statement_timestamp() AS cooldown
      FROM unnest($2::uuid[]) t(id)
      LEFT JOIN vibin.conversations c ON c.user_a=LEAST($1::uuid,t.id) AND c.user_b=GREATEST($1::uuid,t.id)
      LEFT JOIN LATERAL (SELECT * FROM vibin.invitations x
        WHERE x.user_a=LEAST($1::uuid,t.id) AND x.user_b=GREATEST($1::uuid,t.id)
        ORDER BY x.sequence DESC LIMIT 1) i ON true`, [userId, targets]);
    return new Map(rows.map((row: { id: string; conversation_id: string | null; invitation_id: string | null; sender_id: string; pending: boolean; cooldown: boolean }) => {
      const state: Relationship = row.conversation_id
        ? { invitationState: 'connected', invitationId: null, conversationId: row.conversation_id }
        : row.pending ? { invitationState: row.sender_id === userId ? 'outgoing_pending' : 'incoming_pending', invitationId: row.invitation_id, conversationId: null }
        : { invitationState: row.cooldown ? 'cooldown' : 'none', invitationId: null, conversationId: null };
      return [row.id, state];
    }));
  }
}
