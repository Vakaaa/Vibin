import { Body, Controller, Delete, Get, Headers, HttpCode, Param, ParseUUIDPipe, Post, Put, Query, UseGuards } from '@nestjs/common';
import { ApiBearerAuth, ApiCreatedResponse, ApiHeader, ApiNoContentResponse, ApiOkResponse, ApiResponse, ApiTags } from '@nestjs/swagger';
import { isUUID } from 'class-validator';
import { AuthGuard, CurrentUser } from '../accounts/auth.guard';
import { Principal } from '../accounts/accounts.service';
import { RateLimitService } from '../accounts/rate-limit.service';
import { apiError } from '../common/api-error';
import { ErrorResponseDto } from '../common/http-error';
import { BlockPageDto, DeleteAccountDto, EmptySafetyActionDto, FeedbackDto, FeedbackInputDto, ReportInputDto, ReportReceiptDto, SafetyPageQueryDto } from './safety.dto';
import { SafetyService } from './safety.service';

@ApiTags('safety') @ApiBearerAuth() @UseGuards(AuthGuard) @Controller()
@ApiResponse({status:400,type:ErrorResponseDto}) @ApiResponse({status:401,type:ErrorResponseDto})
@ApiResponse({status:404,type:ErrorResponseDto}) @ApiResponse({status:409,type:ErrorResponseDto}) @ApiResponse({status:429,type:ErrorResponseDto})
export class SafetyController {
  constructor(private readonly safety:SafetyService,private readonly limits:RateLimitService){}
  @Get('me/blocks') @ApiOkResponse({type:BlockPageDto})
  async blocks(@CurrentUser() u:Principal,@Query() q:SafetyPageQueryDto):Promise<BlockPageDto>{await this.limits.consume('blocks-read',u.userId,60,60);return this.safety.blocks(u.userId,q);}
  @Put('me/blocks/:userId') @HttpCode(204) @ApiNoContentResponse()
  async block(@CurrentUser() u:Principal,@Param('userId',new ParseUUIDPipe({version:'4'})) id:string,@Body() _dto:EmptySafetyActionDto):Promise<void>{await this.limits.consume('blocks-write',u.userId,30,60);await this.safety.block(u.userId,id.toLowerCase(),true);}
  @Delete('me/blocks/:userId') @HttpCode(204) @ApiNoContentResponse()
  async unblock(@CurrentUser() u:Principal,@Param('userId',new ParseUUIDPipe({version:'4'})) id:string):Promise<void>{await this.limits.consume('blocks-write',u.userId,30,60);await this.safety.block(u.userId,id.toLowerCase(),false);}
  @Post('reports') @ApiCreatedResponse({type:ReportReceiptDto})
  @ApiHeader({name:'Idempotency-Key',required:true,schema:{type:'string',format:'uuid'}})
  async report(@CurrentUser() u:Principal,@Body() dto:ReportInputDto,@Headers('idempotency-key') key?:string):Promise<ReportReceiptDto>{
    if(!key || !isUUID(key,'4'))throw apiError(400,'VALIDATION_ERROR','Idempotency-Key must be a UUID v4');
    await this.limits.consume('reports',u.userId,5,900);return this.safety.report(u.userId,dto,key.toLowerCase());
  }
  @Get('conversations/:conversationId/meeting-feedback') @ApiOkResponse({type:FeedbackDto})
  async feedback(@CurrentUser() u:Principal,@Param('conversationId',new ParseUUIDPipe({version:'4'})) id:string):Promise<FeedbackDto>{await this.limits.consume('meeting-feedback',u.userId,60,60);return this.safety.feedback(u.userId,id);}
  @Put('conversations/:conversationId/meeting-feedback') @ApiOkResponse({type:FeedbackDto})
  async setFeedback(@CurrentUser() u:Principal,@Param('conversationId',new ParseUUIDPipe({version:'4'})) id:string,@Body() dto:FeedbackInputDto):Promise<FeedbackDto>{await this.limits.consume('meeting-feedback',u.userId,60,60);return this.safety.feedback(u.userId,id,dto.metInPerson);}
  @Delete('me') @HttpCode(204) @ApiNoContentResponse()
  async remove(@CurrentUser() u:Principal,@Body() dto:DeleteAccountDto):Promise<void>{await this.limits.consume('delete-account',u.userId,5,900);await this.safety.deleteAccount(u.userId,dto.password);}
}
