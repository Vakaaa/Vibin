import { ApiProperty, ApiPropertyOptional } from '@nestjs/swagger';
import { Type } from 'class-transformer';
import { IsInt, IsOptional, IsString, IsUUID, Length, Matches, Max, MaxLength, Min, NotContains } from 'class-validator';
import { InvitationUserDto } from '../invitations/invitation.dto';

export class ChatPageQueryDto {
  @ApiPropertyOptional({minimum:1,maximum:50,default:20}) @Type(()=>Number) @IsInt() @Min(1) @Max(50) limit=20;
  @ApiPropertyOptional() @IsOptional() @IsString() @MaxLength(2048) cursor?: string;
}
export class MessageQueryDto extends ChatPageQueryDto {
  @ApiPropertyOptional({minimum:0,maximum:2147483647}) @IsOptional() @Type(()=>Number) @IsInt() @Min(0) @Max(2147483647) afterSequence?: number;
}
export class SendMessageDto {
  @ApiProperty({format:'uuid'}) @IsUUID('4') clientMessageId!: string;
  @ApiProperty({minLength:1,maxLength:2000}) @IsString() @Length(1,2000) @Matches(/\S/u) @NotContains('\u0000') text!: string;
}
export class ReadMessageDto {
  @ApiProperty({minimum:0,maximum:2147483647}) @IsInt() @Min(0) @Max(2147483647) lastReadSequence!: number;
}
export class MessageDto {
  @ApiProperty({format:'uuid'}) id!: string;
  @ApiProperty({format:'uuid'}) conversationId!: string;
  @ApiProperty({format:'uuid'}) senderUserId!: string;
  @ApiProperty({format:'uuid'}) clientMessageId!: string;
  @ApiProperty({minimum:1}) sequence!: number;
  @ApiProperty({type:String,nullable:true}) text!: string | null;
  @ApiProperty() isDeleted!: boolean;
  @ApiProperty({format:'date-time'}) createdAt!: string;
}
export class ConversationUserDto extends InvitationUserDto { @ApiProperty() isDeleted!: boolean; }
export class ConversationDto {
  @ApiProperty({format:'uuid'}) id!: string;
  @ApiProperty({type:ConversationUserDto}) otherUser!: ConversationUserDto;
  @ApiProperty({type:MessageDto,nullable:true}) lastMessage!: MessageDto | null;
  @ApiProperty() unreadCount!: number;
  @ApiProperty() lastReadSequence!: number;
  @ApiProperty() sendingAllowed!: boolean;
  @ApiProperty({format:'date-time'}) createdAt!: string;
}
export class ConversationPageDto {
  @ApiProperty({type:[ConversationDto]}) items!: ConversationDto[];
  @ApiProperty({type:String,nullable:true}) nextCursor!: string | null;
  @ApiProperty() totalUnreadCount!: number;
}
export class MessagePageDto {
  @ApiProperty({type:[MessageDto]}) items!: MessageDto[];
  @ApiProperty({type:String,nullable:true}) nextCursor!: string | null;
  @ApiProperty({type:Number,nullable:true}) nextAfterSequence!: number | null;
  @ApiProperty() hasMore!: boolean;
}
export class ReadResultDto {
  @ApiProperty() lastReadSequence!: number;
  @ApiProperty() unreadCount!: number;
  @ApiProperty() totalUnreadCount!: number;
}
