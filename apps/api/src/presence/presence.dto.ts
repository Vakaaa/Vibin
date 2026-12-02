import { ApiProperty } from '@nestjs/swagger';
import { IsIn, IsISO8601, IsNumber, IsUUID, Max, Min } from 'class-validator';

export class RadiusDto {
  @ApiProperty({ enum: [50,100,300,1000], example: 100 }) @IsIn([50,100,300,1000]) radiusMeters!: number;
}
export class LocationDto {
  @ApiProperty({ format: 'uuid' }) @IsUUID('4') availabilityId!: string;
  @ApiProperty({ minimum: -90, maximum: 90, example: 41.2995 })
  @IsNumber({ allowNaN: false, allowInfinity: false }) @Min(-90) @Max(90) latitude!: number;
  @ApiProperty({ minimum: -180, maximum: 180, example: 69.2401 })
  @IsNumber({ allowNaN: false, allowInfinity: false }) @Min(-180) @Max(180) longitude!: number;
  @ApiProperty({ minimum: 0.01, maximum: 100000, example: 10 })
  @IsNumber({ allowNaN: false, allowInfinity: false }) @Min(0.01) @Max(100000) accuracyMeters!: number;
  @ApiProperty({ format: 'date-time' }) @IsISO8601({ strict: true, strictSeparator: true }) capturedAt!: string;
}
export class AvailabilityDto {
  @ApiProperty({ type: String, format: 'uuid', nullable: true }) id!: string | null;
  @ApiProperty({ enum: ['active','paused','expired'] }) status!: 'active' | 'paused' | 'expired';
  @ApiProperty({ enum: [50,100,300,1000] }) radiusMeters!: number;
  @ApiProperty({ type: String, format: 'date-time', nullable: true }) expiresAt!: string | null;
  @ApiProperty({ enum: ['missing','fresh','stale','inaccurate'] }) locationStatus!: 'missing' | 'fresh' | 'stale' | 'inaccurate';
  @ApiProperty({ type: String, format: 'date-time', nullable: true }) locationValidUntil!: string | null;
}
export class LocationResultDto {
  @ApiProperty({ enum: ['fresh','inaccurate'] }) locationStatus!: 'fresh' | 'inaccurate';
  @ApiProperty({ format: 'date-time' }) receivedAt!: string;
  @ApiProperty({ format: 'date-time' }) validUntil!: string;
}
