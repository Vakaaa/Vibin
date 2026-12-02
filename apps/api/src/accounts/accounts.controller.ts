import { Body, Controller, HttpCode, Post, Req, UseGuards } from '@nestjs/common';
import { ApiAcceptedResponse, ApiBearerAuth, ApiNoContentResponse, ApiOkResponse, ApiTags } from '@nestjs/swagger';
import { Request } from 'express';
import { AccountsService, Principal } from './accounts.service';
import { AcceptedDto, CredentialsDto, EmailDto, LoginDto, RefreshDto, ResetPasswordDto, SessionDto, VerifyEmailDto } from './auth.dto';
import { AuthGuard, CurrentUser } from './auth.guard';
import { RateLimitService } from './rate-limit.service';

@ApiTags('accounts')
@Controller('auth')
export class AccountsController {
  constructor(private readonly accounts: AccountsService, private readonly limits: RateLimitService) {}
  private async limit(req: Request, email?: string, scope = 'auth', max = 10): Promise<void> {
    await this.limits.consume('auth-ip', req.ip ?? 'unknown', 60, 900);
    if (email) await this.limits.consume(scope, email, max, 900);
  }
  @Post('register') @HttpCode(202) @ApiAcceptedResponse({ type: AcceptedDto })
  async register(@Body() dto: CredentialsDto, @Req() req: Request): Promise<AcceptedDto> {
    await this.limit(req, dto.email, 'register', 5);
    return this.accounts.register(dto.email, dto.password);
  }
  @Post('login') @HttpCode(200) @ApiOkResponse({ type: SessionDto })
  async login(@Body() dto: LoginDto, @Req() req: Request): Promise<SessionDto> {
    await this.limit(req, dto.email, 'login');
    return this.accounts.login(dto.email, dto.password);
  }
  @Post('email/verify') @HttpCode(204) @ApiNoContentResponse()
  async verify(@Body() dto: VerifyEmailDto, @Req() req: Request): Promise<void> {
    await this.limit(req, dto.email, 'verify');
    await this.accounts.confirmCode(dto.email, dto.code, 'verify', dto.password);
  }
  @Post('email/resend') @HttpCode(202) @ApiAcceptedResponse({ type: AcceptedDto })
  async resend(@Body() dto: EmailDto, @Req() req: Request): Promise<AcceptedDto> {
    await this.limit(req, dto.email, 'resend', 3);
    return this.accounts.requestCode(dto.email, 'verify');
  }
  @Post('password/forgot') @HttpCode(202) @ApiAcceptedResponse({ type: AcceptedDto })
  async forgot(@Body() dto: EmailDto, @Req() req: Request): Promise<AcceptedDto> {
    await this.limit(req, dto.email, 'forgot', 3);
    return this.accounts.requestCode(dto.email, 'reset');
  }
  @Post('password/reset') @HttpCode(204) @ApiNoContentResponse()
  async reset(@Body() dto: ResetPasswordDto, @Req() req: Request): Promise<void> {
    await this.limit(req, dto.email, 'reset');
    await this.accounts.confirmCode(dto.email, dto.code, 'reset', dto.newPassword);
  }
  @Post('refresh') @HttpCode(200) @ApiOkResponse({ type: SessionDto })
  async refresh(@Body() dto: RefreshDto, @Req() req: Request): Promise<SessionDto> {
    await this.limit(req);
    return this.accounts.refresh(dto.refreshToken);
  }
  @Post('logout') @UseGuards(AuthGuard) @ApiBearerAuth() @HttpCode(204) @ApiNoContentResponse()
  async logout(@CurrentUser() principal: Principal): Promise<void> { await this.accounts.logout(principal); }
}
