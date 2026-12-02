import { Body, Controller, Delete, Get, HttpCode, Param, Patch, Post, Put, Query, Res, UploadedFile, UseGuards, UseInterceptors } from '@nestjs/common';
import { FileInterceptor } from '@nestjs/platform-express';
import { ApiBearerAuth, ApiBody, ApiConsumes, ApiNoContentResponse, ApiOkResponse, ApiProduces, ApiTags } from '@nestjs/swagger';
import { Response } from 'express';
import { AuthGuard, CurrentUser } from '../accounts/auth.guard';
import { Principal } from '../accounts/accounts.service';
import { RateLimitService } from '../accounts/rate-limit.service';
import { ProfilesService } from './profiles.service';
import { AvatarService } from './avatar.service';
import { AvatarDto, InterestPageDto, InterestQueryDto, ProfileDto, SelectedInterestsDto, SetInterestsDto, UpdateProfileDto } from './profile.dto';

@ApiTags('profiles') @ApiBearerAuth() @UseGuards(AuthGuard) @Controller('me')
export class ProfilesController {
  constructor(private readonly profiles: ProfilesService, private readonly avatars: AvatarService, private readonly limits: RateLimitService) {}
  @Get() @ApiOkResponse({ type: ProfileDto })
  get(@CurrentUser() user: Principal): Promise<ProfileDto> { return this.profiles.get(user.userId); }
  @Patch() @ApiOkResponse({ type: ProfileDto })
  update(@CurrentUser() user: Principal, @Body() dto: UpdateProfileDto): Promise<ProfileDto> { return this.profiles.update(user.userId, dto); }
  @Put('interests') @ApiOkResponse({ type: SelectedInterestsDto })
  interests(@CurrentUser() user: Principal, @Body() dto: SetInterestsDto): Promise<SelectedInterestsDto> { return this.profiles.selectInterests(user.userId, dto.interestIds); }
  @Post('avatar') @HttpCode(200) @ApiOkResponse({ type: AvatarDto }) @ApiConsumes('multipart/form-data')
  @ApiBody({ schema: { type: 'object', required: ['file'], properties: { file: { type: 'string', format: 'binary' } } } })
  @UseInterceptors(FileInterceptor('file', { limits: { fileSize: 5 * 1024 * 1024, files: 1, fields: 0 } }))
  async upload(@CurrentUser() user: Principal, @UploadedFile() file?: Express.Multer.File): Promise<AvatarDto> {
    await this.limits.consume('avatar', user.userId, 10, 900);
    return this.avatars.save(user.userId, file);
  }
  @Delete('avatar') @HttpCode(204) @ApiNoContentResponse()
  async remove(@CurrentUser() user: Principal): Promise<void> { await this.avatars.remove(user.userId); }
}

@ApiTags('interests') @ApiBearerAuth() @UseGuards(AuthGuard) @Controller('interests')
export class InterestsController {
  constructor(private readonly profiles: ProfilesService) {}
  @Get() @ApiOkResponse({ type: InterestPageDto })
  list(@Query() query: InterestQueryDto): Promise<InterestPageDto> { return this.profiles.catalog(query); }
}

@ApiTags('media') @Controller('media/avatars')
export class AvatarController {
  constructor(private readonly avatars: AvatarService) {}
  @Get(':key') @ApiProduces('image/webp')
  @ApiOkResponse({ schema: { type: 'string', format: 'binary' } })
  async get(@Param('key') key: string, @Res() response: Response): Promise<void> {
    const content = await this.avatars.read(key);
    response.type('image/webp').send(content);
  }
}
