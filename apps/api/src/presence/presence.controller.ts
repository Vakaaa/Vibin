import { Body, Controller, Delete, Get, Headers, HttpCode, Patch, Post, Put, UseGuards } from '@nestjs/common';
import { ApiBearerAuth, ApiCreatedResponse, ApiHeader, ApiNoContentResponse, ApiOkResponse, ApiResponse, ApiTags } from '@nestjs/swagger';
import { isUUID } from 'class-validator';
import { AuthGuard, CurrentUser } from '../accounts/auth.guard';
import { Principal } from '../accounts/accounts.service';
import { RateLimitService } from '../accounts/rate-limit.service';
import { apiError } from '../common/api-error';
import { ErrorResponseDto } from '../common/http-error';
import { AvailabilityDto, LocationDto, LocationResultDto, RadiusDto } from './presence.dto';
import { PresenceService } from './presence.service';

@ApiTags('presence') @ApiBearerAuth() @UseGuards(AuthGuard) @Controller('me')
@ApiResponse({ status: 400, type: ErrorResponseDto, description: 'Invalid body, Idempotency-Key or timestamp' })
@ApiResponse({ status: 401, type: ErrorResponseDto })
@ApiResponse({ status: 409, type: ErrorResponseDto, description: 'Profile incomplete, availability conflict, stale or out-of-order location' })
@ApiResponse({ status: 429, type: ErrorResponseDto })
export class PresenceController {
  constructor(private readonly presence: PresenceService, private readonly limits: RateLimitService) {}
  @Get('availability') @ApiOkResponse({ type: AvailabilityDto })
  async get(@CurrentUser() user: Principal): Promise<AvailabilityDto> {
    await this.limits.consume('availability-read', user.userId, 60, 60);
    return this.presence.get(user.userId);
  }
  @Post('availability') @ApiCreatedResponse({ type: AvailabilityDto })
  @ApiHeader({ name: 'Idempotency-Key', required: true, schema: { type: 'string', format: 'uuid' }, description: 'UUID v4; replay retained for 24 hours' })
  async start(@CurrentUser() user: Principal, @Body() dto: RadiusDto, @Headers('idempotency-key') key?: string): Promise<AvailabilityDto> {
    if (!key || !isUUID(key, '4')) throw apiError(400, 'VALIDATION_ERROR', 'Idempotency-Key must be a UUID v4');
    await this.limits.consume('availability-start', user.userId, 10, 60);
    return this.presence.start(user.userId, dto.radiusMeters, key.toLowerCase());
  }
  @Patch('availability') @ApiOkResponse({ type: AvailabilityDto })
  async radius(@CurrentUser() user: Principal, @Body() dto: RadiusDto): Promise<AvailabilityDto> {
    await this.limits.consume('availability-radius', user.userId, 30, 60);
    return this.presence.changeRadius(user.userId, dto.radiusMeters);
  }
  @Delete('availability') @HttpCode(204) @ApiNoContentResponse()
  async pause(@CurrentUser() user: Principal): Promise<void> { await this.presence.pause(user.userId); }
  @Put('location') @ApiOkResponse({ type: LocationResultDto })
  async locate(@CurrentUser() user: Principal, @Body() dto: LocationDto): Promise<LocationResultDto> {
    await this.limits.consume('location', user.userId, 30, 60);
    return this.presence.locate(user.userId, dto);
  }
}
