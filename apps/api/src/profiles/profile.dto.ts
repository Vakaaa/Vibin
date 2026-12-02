import { ApiProperty, ApiPropertyOptional } from '@nestjs/swagger';
import { Transform, Type } from 'class-transformer';
import { ArrayMaxSize, ArrayUnique, IsArray, IsIn, IsInt, IsOptional, IsString, IsUUID, Length, Max, MaxLength, Min, ValidateIf } from 'class-validator';

export class UpdateProfileDto {
  @ApiPropertyOptional({ minLength: 1, maxLength: 50 })
  @Transform(({ value }) => typeof value === 'string' ? value.trim() : value)
  @ValidateIf((_o, value) => value !== undefined) @IsString() @Length(1, 50) displayName?: string;
  @ApiPropertyOptional({ maxLength: 300 })
  @ValidateIf((_o, value) => value !== undefined) @IsString() @MaxLength(300) bio?: string;
}
export class SetInterestsDto {
  @ApiProperty({ type: [String], maxItems: 20 })
  @IsArray() @ArrayMaxSize(20) @ArrayUnique() @IsUUID('4', { each: true }) interestIds!: string[];
}
export class InterestQueryDto {
  @ApiPropertyOptional({ enum: ['music', 'movies', 'books', 'hobbies'] })
  @IsOptional() @IsIn(['music', 'movies', 'books', 'hobbies']) category?: string;
  @ApiPropertyOptional({ maxLength: 100 }) @IsOptional() @IsString() @MaxLength(100) q?: string;
  @ApiPropertyOptional() @IsOptional() @IsString() @MaxLength(2048) cursor?: string;
  @ApiPropertyOptional({ default: 20, minimum: 1, maximum: 50 })
  @IsOptional() @Type(() => Number) @IsInt() @Min(1) @Max(50) limit = 20;
}
export class InterestDto {
  @ApiProperty({ format: 'uuid' }) id!: string;
  @ApiProperty() name!: string;
  @ApiProperty({ enum: ['music','movies','books','hobbies'] }) category!: string;
}
export class ProfileDto {
  @ApiProperty({ format: 'uuid' }) id!: string;
  @ApiProperty() displayName!: string;
  @ApiProperty() bio!: string;
  @ApiProperty({ type: String, nullable: true }) avatarUrl!: string | null;
  @ApiProperty({ type: [InterestDto] }) interests!: InterestDto[];
  @ApiProperty() profileComplete!: boolean;
}
export class InterestPageDto {
  @ApiProperty({ type: [InterestDto] }) items!: InterestDto[];
  @ApiProperty({ type: String, nullable: true }) nextCursor!: string | null;
}
export class SelectedInterestsDto {
  @ApiProperty({ type: [InterestDto] }) interests!: InterestDto[];
  @ApiProperty() profileComplete!: boolean;
}
export class AvatarDto {
  @ApiProperty() avatarUrl!: string;
}
