import { ArgumentsHost, Catch, ExceptionFilter, HttpException, Logger } from '@nestjs/common';
import { ApiProperty } from '@nestjs/swagger';
import { randomUUID } from 'node:crypto';
import { Request, Response } from 'express';

export class ErrorBodyDto {
  @ApiProperty({ example: 'SERVICE_UNAVAILABLE' }) code!: string;
  @ApiProperty({ example: 'Service is not ready' }) message!: string;
  @ApiProperty({ format: 'uuid' }) requestId!: string;
  @ApiProperty({ type: 'object', additionalProperties: true }) details!: Record<string, unknown>;
}

export class ErrorResponseDto {
  @ApiProperty({ type: ErrorBodyDto }) error!: ErrorBodyDto;
}

@Catch()
export class HttpErrorFilter implements ExceptionFilter {
  private readonly logger = new Logger(HttpErrorFilter.name);

  catch(exception: unknown, host: ArgumentsHost): void {
    const response = host.switchToHttp().getResponse<Response>();
    const request = host.switchToHttp().getRequest<Request>();
    const requestId = String(response.locals.requestId ?? randomUUID());
    const isHttp = exception instanceof HttpException;
    // Express body parser errors happen before controllers and must not become 500s.
    const parserError = exception as { type?: string; status?: number } | null;
    const parserStatus = parserError?.type === 'entity.parse.failed' ? 400
      : parserError?.type === 'entity.too.large' ? 413 : undefined;
    const status = isHttp ? exception.getStatus() : parserStatus ?? 500;
    const raw = isHttp ? exception.getResponse() : undefined;
    const payload = raw && typeof raw === 'object' ? raw as Record<string, unknown> : {};
    const defaults: Record<number, [string, string]> = {
      400: ['VALIDATION_ERROR', 'Invalid request'],
      401: ['UNAUTHORIZED', 'Authentication required'],
      403: ['FORBIDDEN', 'Action is not allowed'],
      404: ['RESOURCE_NOT_FOUND', 'Resource not found'],
      413: ['PAYLOAD_TOO_LARGE', 'Request body is too large'],
      429: ['RATE_LIMITED', 'Too many requests'],
      503: ['SERVICE_UNAVAILABLE', 'Service is not ready'],
    };
    const [defaultCode, defaultMessage] = defaults[status] ?? ['INTERNAL_ERROR', 'Internal server error'];
    const code = typeof payload.code === 'string' ? payload.code : defaultCode;
    // Only explicitly structured application messages are exposed. Nest's default
    // 404 message includes the URL, which can contain sensitive query parameters.
    const message = typeof payload.code === 'string' && typeof payload.message === 'string'
      ? payload.message : defaultMessage;
    if (status === 500) this.logger.error(JSON.stringify({ requestId, method: request.method, code }));
    if (status === 429) {
      const seconds = (payload.details as Record<string, unknown> | undefined)?.retryAfterSeconds;
      if (typeof seconds === 'number') response.setHeader('Retry-After', String(seconds));
    }
    response.status(status).json({ error: { code, message, requestId, details: payload.details ?? {} } });
  }
}
