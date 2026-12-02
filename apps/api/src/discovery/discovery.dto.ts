import { Type } from 'class-transformer';
import { IsInt, IsOptional, IsString, Max, MaxLength, Min } from 'class-validator';
import { ApiProperty, ApiPropertyOptional } from '@nestjs/swagger';
import { InterestDto } from '../profiles/profile.dto';

export class DiscoveryQueryDto {
  @ApiPropertyOptional({ minimum: 1, maximum: 50, default: 20 })
  @Type(() => Number) @IsInt() @Min(1) @Max(50) limit = 20;
  @ApiPropertyOptional() @IsOptional() @IsString() @MaxLength(2048) cursor?: string;
}
export class DiscoveryCardDto {
  @ApiProperty({ format: 'uuid' }) userId!: string;
  @ApiProperty() displayName!: string;
  @ApiProperty() bio!: string;
  @ApiProperty({ type: String, nullable: true }) avatarUrl!: string | null;
  @ApiProperty({ type: [InterestDto] }) commonInterests!: InterestDto[];
  @ApiProperty() commonInterestCount!: number;
  @ApiProperty({ enum: ['nearby','within_1km'] }) proximity!: 'nearby' | 'within_1km';
  @ApiProperty({ enum: ['none','incoming_pending','outgoing_pending','connected','cooldown'] })
  invitationState!: 'none' | 'incoming_pending' | 'outgoing_pending' | 'connected' | 'cooldown';
  @ApiProperty({ type: String, nullable: true }) invitationId!: string | null;
  @ApiProperty({ type: String, nullable: true }) conversationId!: string | null;
}
export class DiscoverySummaryDto {
  @ApiProperty() matchingUsersCount!: number;
  @ApiProperty({ enum: [50,100,300,1000] }) radiusMeters!: number;
}
export class DiscoveryPageDto {
  @ApiProperty({ type: [DiscoveryCardDto] }) items!: DiscoveryCardDto[];
  @ApiProperty({ type: String, nullable: true }) nextCursor!: string | null;
  @ApiProperty({ type: DiscoverySummaryDto }) summary!: DiscoverySummaryDto;
  @ApiProperty({ format: 'date-time' }) generatedAt!: string;
}
