import { Controller, Get, Param, ParseUUIDPipe, Query, UseGuards } from '@nestjs/common';
import { ApiBearerAuth, ApiOkResponse, ApiResponse, ApiTags } from '@nestjs/swagger';
import { AuthGuard, CurrentUser } from '../accounts/auth.guard';
import { Principal } from '../accounts/accounts.service';
import { RateLimitService } from '../accounts/rate-limit.service';
import { DiscoveryCardDto, DiscoveryPageDto, DiscoveryQueryDto } from './discovery.dto';
import { DiscoveryService } from './discovery.service';
import { ErrorResponseDto } from '../common/http-error';

@ApiTags('discovery') @ApiBearerAuth() @UseGuards(AuthGuard) @Controller('discovery')
@ApiResponse({ status: 400, type: ErrorResponseDto, description: 'Invalid query or expired/incompatible cursor' })
@ApiResponse({ status: 401, type: ErrorResponseDto })
@ApiResponse({ status: 409, type: ErrorResponseDto, description: 'Complete profile and active availability with a fresh, accurate location required' })
@ApiResponse({ status: 429, type: ErrorResponseDto })
export class DiscoveryController {
  constructor(private readonly discovery: DiscoveryService, private readonly limits: RateLimitService) {}
  @Get() @ApiOkResponse({ type: DiscoveryPageDto })
  async list(@CurrentUser() user: Principal, @Query() query: DiscoveryQueryDto): Promise<DiscoveryPageDto> {
    await this.limits.consume('discovery', user.userId, 60, 60);
    return this.discovery.list(user.userId, query);
  }
  @Get('users/:userId') @ApiOkResponse({ type: DiscoveryCardDto })
  @ApiResponse({ status: 404, type: ErrorResponseDto, description: 'User does not satisfy current discovery filters' })
  async card(@CurrentUser() user: Principal, @Param('userId', new ParseUUIDPipe({ version: '4' })) target: string): Promise<DiscoveryCardDto> {
    await this.limits.consume('discovery', user.userId, 60, 60);
    return this.discovery.get(user.userId, target);
  }
}
