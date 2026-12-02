import { ApiProperty, ApiPropertyOptional } from '@nestjs/swagger';
import { IsBoolean, IsIn, IsOptional, IsString, IsUUID, Length, MaxLength, NotContains } from 'class-validator';
import { ChatPageQueryDto } from '../chat/chat.dto';

export class SafetyPageQueryDto extends ChatPageQueryDto {}
export class EmptySafetyActionDto {}
export class ReportInputDto {
  @ApiProperty({format:'uuid'}) @IsUUID('4') reportedUserId!: string;
  @ApiProperty({enum:['spam','harassment','fake_profile','other']}) @IsIn(['spam','harassment','fake_profile','other']) reason!: string;
  @ApiPropertyOptional({maxLength:1000}) @IsOptional() @IsString() @MaxLength(1000) @NotContains('\u0000') details?: string;
  @ApiPropertyOptional({format:'uuid'}) @IsOptional() @IsUUID('4') messageId?: string;
}
export class ReportReceiptDto {
  @ApiProperty({format:'uuid'}) id!: string;
  @ApiProperty({enum:['received']}) status!: 'received';
  @ApiProperty({format:'date-time'}) createdAt!: string;
}
export class BlockDto {
  @ApiProperty({format:'uuid'}) userId!: string;
  @ApiProperty() displayName!: string;
  @ApiProperty({type:String,nullable:true}) avatarUrl!: string | null;
  @ApiProperty({format:'date-time'}) createdAt!: string;
}
export class BlockPageDto {
  @ApiProperty({type:[BlockDto]}) items!: BlockDto[];
  @ApiProperty({type:String,nullable:true}) nextCursor!: string | null;
}
export class FeedbackInputDto { @ApiProperty() @IsBoolean() metInPerson!: boolean; }
export class FeedbackDto {
  @ApiProperty({type:Boolean,nullable:true}) metInPerson!: boolean | null;
  @ApiProperty({type:String,format:'date-time',nullable:true}) updatedAt!: string | null;
}
export class DeleteAccountDto {
  @ApiProperty({minLength:12,maxLength:128,writeOnly:true}) @IsString() @Length(12,128) password!: string;
}
