import { CanActivate, createParamDecorator, ExecutionContext, Injectable } from '@nestjs/common';
import { Request } from 'express';
import { AccountsService, Principal } from './accounts.service';

export type AuthenticatedRequest = Request & { principal: Principal };
@Injectable()
export class AuthGuard implements CanActivate {
  constructor(private readonly accounts: AccountsService) {}
  async canActivate(context: ExecutionContext): Promise<boolean> {
    const request = context.switchToHttp().getRequest<AuthenticatedRequest>();
    request.principal = await this.accounts.authenticate(request.headers.authorization);
    return true;
  }
}
export const CurrentUser = createParamDecorator((_data: unknown, context: ExecutionContext): Principal =>
  context.switchToHttp().getRequest<AuthenticatedRequest>().principal);
