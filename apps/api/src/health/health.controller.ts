import { Controller, Get, ServiceUnavailableException } from '@nestjs/common';
import { ApiOkResponse, ApiOperation, ApiProperty, ApiServiceUnavailableResponse, ApiTags } from '@nestjs/swagger';
import { ErrorResponseDto } from '../common/http-error';
import { DatabaseService } from '../database/database.service';

export class LiveResponseDto {
  @ApiProperty({ enum: ['ok'] }) status: 'ok' = 'ok';
}

export class ReadyChecksDto {
  @ApiProperty({ enum: ['up'] }) database: 'up' = 'up';
  @ApiProperty({ enum: ['up'] }) postgis: 'up' = 'up';
  @ApiProperty({ enum: ['up'] }) migrations: 'up' = 'up';
}

export class ReadyResponseDto extends LiveResponseDto {
  @ApiProperty({ type: ReadyChecksDto }) checks!: ReadyChecksDto;
}

@ApiTags('health')
@Controller('health')
export class HealthController {
  constructor(private readonly database: DatabaseService) {}

  @Get('live')
  @ApiOperation({ summary: 'Process liveness; independent of the database' })
  @ApiOkResponse({ type: LiveResponseDto })
  live(): LiveResponseDto { return { status: 'ok' }; }

  @Get('ready')
  @ApiOperation({ summary: 'Database, PostGIS and applied migrations readiness' })
  @ApiOkResponse({ type: ReadyResponseDto })
  @ApiServiceUnavailableResponse({ type: ErrorResponseDto })
  async ready(): Promise<ReadyResponseDto> {
    const checks = await this.database.check();
    if (Object.values(checks).some((value) => value !== 'up')) {
      throw new ServiceUnavailableException({
        code: 'SERVICE_UNAVAILABLE', message: 'Service is not ready', details: { checks },
      });
    }
    return { status: 'ok', checks: { database: 'up', postgis: 'up', migrations: 'up' } };
  }
}
