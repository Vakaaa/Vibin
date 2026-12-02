import { EntityManager } from 'typeorm';
import { apiError } from './api-error';

// Mutations must recheck after their user lock: a request may have passed the
// auth guard just before account deletion committed.
export async function lockActiveUser(tx: EntityManager,userId: string): Promise<void> {
  const [row]=await tx.query('SELECT deleted_at FROM vibin.users WHERE id=$1 FOR UPDATE',[userId]);
  if(!row || row.deleted_at) throw apiError(401,'UNAUTHORIZED','Account is unavailable');
}
