import { Body, Controller, Get, Headers, HttpCode, Param, ParseUUIDPipe, Post, Query, UseGuards } from '@nestjs/common';
import { ApiBearerAuth, ApiCreatedResponse, ApiHeader, ApiOkResponse, ApiResponse, ApiTags } from '@nestjs/swagger';
import { isUUID } from 'class-validator';
import { AuthGuard, CurrentUser } from '../accounts/auth.guard';
import { Principal } from '../accounts/accounts.service';
import { RateLimitService } from '../accounts/rate-limit.service';
import { apiError } from '../common/api-error';
import { ErrorResponseDto } from '../common/http-error';
import { AcceptedInvitationDto, CreateInvitationDto, EmptyInvitationActionDto, InvitationDto, InvitationPageDto, InvitationQueryDto } from './invitation.dto';
import { InvitationsService } from './invitations.service';

@ApiTags('invitations') @ApiBearerAuth() @UseGuards(AuthGuard) @Controller('invitations')
@ApiResponse({status:400,type:ErrorResponseDto}) @ApiResponse({status:401,type:ErrorResponseDto})
@ApiResponse({status:403,type:ErrorResponseDto}) @ApiResponse({status:404,type:ErrorResponseDto})
@ApiResponse({status:409,type:ErrorResponseDto}) @ApiResponse({status:410,type:ErrorResponseDto})
@ApiResponse({status:429,type:ErrorResponseDto})
export class InvitationsController {
  constructor(private readonly invitations: InvitationsService,private readonly limits: RateLimitService) {}
  @Get() @ApiOkResponse({type:InvitationPageDto})
  async list(@CurrentUser() user: Principal,@Query() query: InvitationQueryDto): Promise<InvitationPageDto> {
    await this.limits.consume('invitations-read',user.userId,60,60);
    return this.invitations.list(user.userId,query);
  }
  @Get(':invitationId') @ApiOkResponse({type:InvitationDto})
  async get(@CurrentUser() user: Principal,@Param('invitationId',new ParseUUIDPipe({version:'4'})) id: string): Promise<InvitationDto> {
    await this.limits.consume('invitations-read',user.userId,60,60);
    return this.invitations.get(user.userId,id);
  }
  @Post() @ApiCreatedResponse({type:InvitationDto})
  @ApiHeader({name:'Idempotency-Key',required:true,schema:{type:'string',format:'uuid'},description:'UUID v4, retained for 24 hours'})
  async create(@CurrentUser() user: Principal,@Body() dto: CreateInvitationDto,@Headers('idempotency-key') key?: string): Promise<InvitationDto> {
    if(!key || !isUUID(key,'4')) throw apiError(400,'VALIDATION_ERROR','Idempotency-Key must be a UUID v4');
    await this.limits.consume('invitations-create-minute',user.userId,10,60);
    await this.limits.consume('invitations-create-day',user.userId,50,86400);
    return this.invitations.create(user.userId,dto.recipientUserId.toLowerCase(),key.toLowerCase());
  }
  @Post(':invitationId/accept') @HttpCode(200) @ApiOkResponse({type:AcceptedInvitationDto})
  async accept(@CurrentUser() user: Principal,@Param('invitationId',new ParseUUIDPipe({version:'4'})) id: string,@Body() _dto: EmptyInvitationActionDto): Promise<AcceptedInvitationDto> {
    await this.limits.consume('invitations-action',user.userId,60,60);
    const invitation=await this.invitations.act(user.userId,id,'accept');
    return {invitation,conversationId:invitation.conversationId!};
  }
  @Post(':invitationId/decline') @HttpCode(200) @ApiOkResponse({type:InvitationDto})
  async decline(@CurrentUser() user: Principal,@Param('invitationId',new ParseUUIDPipe({version:'4'})) id: string,@Body() _dto: EmptyInvitationActionDto): Promise<InvitationDto> {
    await this.limits.consume('invitations-action',user.userId,60,60);
    return this.invitations.act(user.userId,id,'decline');
  }
  @Post(':invitationId/cancel') @HttpCode(200) @ApiOkResponse({type:InvitationDto})
  async cancel(@CurrentUser() user: Principal,@Param('invitationId',new ParseUUIDPipe({version:'4'})) id: string,@Body() _dto: EmptyInvitationActionDto): Promise<InvitationDto> {
    await this.limits.consume('invitations-action',user.userId,60,60);
    return this.invitations.act(user.userId,id,'cancel');
  }
}
