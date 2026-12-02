import { Body, Controller, Get, Param, ParseUUIDPipe, Post, Put, Query, Res, UseGuards } from '@nestjs/common';
import { ApiBearerAuth, ApiCreatedResponse, ApiOkResponse, ApiResponse, ApiTags } from '@nestjs/swagger';
import { Response } from 'express';
import { AuthGuard, CurrentUser } from '../accounts/auth.guard';
import { Principal } from '../accounts/accounts.service';
import { RateLimitService } from '../accounts/rate-limit.service';
import { ErrorResponseDto } from '../common/http-error';
import { ChatService } from './chat.service';
import { ChatPageQueryDto, ConversationDto, ConversationPageDto, MessageDto, MessagePageDto, MessageQueryDto, ReadMessageDto, ReadResultDto, SendMessageDto } from './chat.dto';

@ApiTags('chat') @ApiBearerAuth() @UseGuards(AuthGuard) @Controller('conversations')
@ApiResponse({status:400,type:ErrorResponseDto}) @ApiResponse({status:401,type:ErrorResponseDto})
@ApiResponse({status:403,type:ErrorResponseDto}) @ApiResponse({status:404,type:ErrorResponseDto})
@ApiResponse({status:409,type:ErrorResponseDto}) @ApiResponse({status:429,type:ErrorResponseDto})
export class ChatController {
  constructor(private readonly chat:ChatService,private readonly limits:RateLimitService) {}
  @Get() @ApiOkResponse({type:ConversationPageDto})
  async list(@CurrentUser() user:Principal,@Query() query:ChatPageQueryDto):Promise<ConversationPageDto> {
    await this.limits.consume('chat-query',user.userId,120,60);return this.chat.list(user.userId,query);
  }
  @Get(':conversationId') @ApiOkResponse({type:ConversationDto})
  async get(@CurrentUser() user:Principal,@Param('conversationId',new ParseUUIDPipe({version:'4'})) id:string):Promise<ConversationDto> {
    await this.limits.consume('chat-query',user.userId,120,60);return this.chat.get(user.userId,id);
  }
  @Get(':conversationId/messages') @ApiOkResponse({type:MessagePageDto})
  async messages(@CurrentUser() user:Principal,@Param('conversationId',new ParseUUIDPipe({version:'4'})) id:string,@Query() query:MessageQueryDto):Promise<MessagePageDto> {
    await this.limits.consume('chat-query',user.userId,120,60);return this.chat.messages(user.userId,id,query);
  }
  @Post(':conversationId/messages') @ApiCreatedResponse({type:MessageDto}) @ApiOkResponse({type:MessageDto,description:'Idempotent replay'})
  async send(@CurrentUser() user:Principal,@Param('conversationId',new ParseUUIDPipe({version:'4'})) id:string,@Body() dto:SendMessageDto,@Res({passthrough:true}) response:Response):Promise<MessageDto> {
    await this.limits.consume('chat-send',user.userId,60,60);
    const result=await this.chat.send(user.userId,id,dto);response.status(result.created?201:200);return result.message;
  }
  @Put(':conversationId/read') @ApiOkResponse({type:ReadResultDto})
  async read(@CurrentUser() user:Principal,@Param('conversationId',new ParseUUIDPipe({version:'4'})) id:string,@Body() dto:ReadMessageDto):Promise<ReadResultDto> {
    await this.limits.consume('chat-read',user.userId,60,60);return this.chat.read(user.userId,id,dto.lastReadSequence);
  }
}
