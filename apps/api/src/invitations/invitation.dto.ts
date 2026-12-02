import { ApiProperty, ApiPropertyOptional } from '@nestjs/swagger';
import { Type } from 'class-transformer';
import { IsIn, IsInt, IsOptional, IsString, IsUUID, Max, MaxLength, Min } from 'class-validator';
import { InterestDto } from '../profiles/profile.dto';

export const INVITATION_STATUSES = ['pending','accepted','declined','expired','cancelled'] as const;
export type InvitationStatus = typeof INVITATION_STATUSES[number];
export class CreateInvitationDto {
  @ApiProperty({ format: 'uuid' }) @IsUUID('4') recipientUserId!: string;
}
export class InvitationQueryDto {
  @ApiProperty({ enum: ['incoming','outgoing'] }) @IsIn(['incoming','outgoing']) direction!: 'incoming' | 'outgoing';
  @ApiPropertyOptional({ enum: INVITATION_STATUSES }) @IsOptional() @IsIn(INVITATION_STATUSES) status?: InvitationStatus;
  @ApiPropertyOptional({ default: 20, minimum: 1, maximum: 50 }) @Type(() => Number) @IsInt() @Min(1) @Max(50) limit = 20;
  @ApiPropertyOptional() @IsOptional() @IsString() @MaxLength(2048) cursor?: string;
}
export class EmptyInvitationActionDto {}
export class InvitationUserDto {
  @ApiProperty({ format: 'uuid' }) userId!: string;
  @ApiProperty() displayName!: string;
  @ApiProperty({ type: String, nullable: true }) avatarUrl!: string | null;
}
export class InvitationDto {
  @ApiProperty({ format: 'uuid' }) id!: string;
  @ApiProperty({ type: InvitationUserDto }) sender!: InvitationUserDto;
  @ApiProperty({ type: InvitationUserDto }) recipient!: InvitationUserDto;
  @ApiProperty({ type: [InterestDto] }) commonInterests!: InterestDto[];
  @ApiProperty({ enum: INVITATION_STATUSES }) status!: InvitationStatus;
  @ApiProperty({ format: 'date-time' }) createdAt!: string;
  @ApiProperty({ format: 'date-time' }) expiresAt!: string;
  @ApiProperty({ type: String, format: 'date-time', nullable: true }) respondedAt!: string | null;
  @ApiProperty({ type: String, format: 'uuid', nullable: true }) conversationId!: string | null;
}
export class InvitationPageDto {
  @ApiProperty({ type: [InvitationDto] }) items!: InvitationDto[];
  @ApiProperty({ type: String, nullable: true }) nextCursor!: string | null;
}
export class AcceptedInvitationDto {
  @ApiProperty({ type: InvitationDto }) invitation!: InvitationDto;
  @ApiProperty({ format: 'uuid' }) conversationId!: string;
}
