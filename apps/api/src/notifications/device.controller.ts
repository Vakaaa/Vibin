import { Body, Controller, Delete, HttpCode, Param, ParseUUIDPipe, Put, UseGuards } from '@nestjs/common';
import { ApiBearerAuth, ApiNoContentResponse, ApiOkResponse, ApiResponse, ApiTags } from '@nestjs/swagger';
import { AuthGuard, CurrentUser } from '../accounts/auth.guard';
import { Principal } from '../accounts/accounts.service';
import { RateLimitService } from '../accounts/rate-limit.service';
import { ErrorResponseDto } from '../common/http-error';
import { DeviceInputDto, DeviceDto } from './device.dto';
import { DeviceService } from './device.service';

@ApiTags('devices') @ApiBearerAuth() @UseGuards(AuthGuard) @Controller('me/devices')
@ApiResponse({status:400,type:ErrorResponseDto}) @ApiResponse({status:401,type:ErrorResponseDto})
@ApiResponse({status:409,type:ErrorResponseDto}) @ApiResponse({status:429,type:ErrorResponseDto})
export class DeviceController {
  constructor(private readonly devices:DeviceService,private readonly limits:RateLimitService){}
  @Put(':installationId') @ApiOkResponse({type:DeviceDto})
  async register(@CurrentUser() u:Principal,@Param('installationId',new ParseUUIDPipe({version:'4'})) id:string,@Body() dto:DeviceInputDto):Promise<DeviceDto>{
    await this.limits.consume('devices',u.userId,30,60);return this.devices.register(u,id.toLowerCase(),dto);
  }
  @Delete(':installationId') @HttpCode(204) @ApiNoContentResponse()
  async remove(@CurrentUser() u:Principal,@Param('installationId',new ParseUUIDPipe({version:'4'})) id:string):Promise<void>{
    await this.limits.consume('devices',u.userId,30,60);await this.devices.remove(u,id.toLowerCase());
  }
}
