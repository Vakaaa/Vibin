import { ApiProperty } from '@nestjs/swagger';
import { Transform } from 'class-transformer';
import { IsEmail, IsString, Length, Matches, MaxLength } from 'class-validator';

export class EmailDto {
  @ApiProperty({ example: 'aziz@example.com', maxLength: 254 })
  @Transform(({ value }) => typeof value === 'string' ? value.trim().toLowerCase() : value)
  @IsEmail() @MaxLength(254) email!: string;
}
export class CredentialsDto extends EmailDto {
  @ApiProperty({ minLength: 12, maxLength: 128, format: 'password' })
  @IsString() @Length(12, 128) password!: string;
}
export class LoginDto extends EmailDto {
  @ApiProperty({ maxLength: 128, format: 'password' })
  @IsString() @Length(1, 128) password!: string;
}
export class EmailCodeDto extends EmailDto {
  @ApiProperty({ example: '12345678', pattern: '^\\d{8}$' })
  @IsString() @Matches(/^\d{8}$/) code!: string;
}
export class VerifyEmailDto extends EmailCodeDto {
  @ApiProperty({ minLength: 12, maxLength: 128, format: 'password', description: 'Password chosen by the email owner; committed together with email confirmation.' })
  @IsString() @Length(12, 128) password!: string;
}
export class ResetPasswordDto extends EmailCodeDto {
  @ApiProperty({ minLength: 12, maxLength: 128, format: 'password' })
  @IsString() @Length(12, 128) newPassword!: string;
}
export class RefreshDto {
  @ApiProperty() @IsString() @Matches(/^[A-Za-z0-9_-]{43}$/) refreshToken!: string;
}
export class AcceptedDto {
  @ApiProperty({ example: 'If the request is eligible, an email will be sent.' }) message!: string;
}
export class SessionDto {
  @ApiProperty() accessToken!: string;
  @ApiProperty({ format: 'date-time' }) accessTokenExpiresAt!: string;
  @ApiProperty() refreshToken!: string;
  @ApiProperty({ format: 'date-time' }) refreshTokenExpiresAt!: string;
  @ApiProperty({ format: 'uuid' }) userId!: string;
  @ApiProperty() profileComplete!: boolean;
}
