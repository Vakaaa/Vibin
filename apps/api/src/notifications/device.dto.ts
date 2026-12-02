import { ApiProperty } from '@nestjs/swagger';
import { IsIn, IsString, Length, Matches } from 'class-validator';
export class DeviceInputDto {
  @ApiProperty({enum:['ios','android']}) @IsIn(['ios','android']) platform!: 'ios'|'android';
  @ApiProperty({minLength:20,maxLength:4096,writeOnly:true}) @IsString() @Length(20,4096) @Matches(/^[\x21-\x7e]+$/) pushToken!:string;
}
export class DeviceDto {
  @ApiProperty({format:'uuid'}) installationId!:string;
  @ApiProperty({enum:['ios','android']}) platform!:'ios'|'android';
  @ApiProperty({format:'date-time'}) updatedAt!:string;
}
