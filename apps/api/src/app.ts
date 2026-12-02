import 'reflect-metadata';
import { BadRequestException, LoggerService, RequestMethod, ValidationPipe } from '@nestjs/common';
import { NestFactory } from '@nestjs/core';
import { NestExpressApplication } from '@nestjs/platform-express';
import { DocumentBuilder, OpenAPIObject, SwaggerModule } from '@nestjs/swagger';
import { randomUUID } from 'node:crypto';
import { Request, Response, NextFunction } from 'express';
import helmet from 'helmet';
import { AppModule } from './app.module';
import { AppConfig } from './config/environment';
import { HttpErrorFilter } from './common/http-error';
import { RealtimeService } from './chat/realtime.service';

export function createOpenApi(app: NestExpressApplication): OpenAPIObject {
  return SwaggerModule.createDocument(app, new DocumentBuilder()
    .setTitle('Vibin API')
    .setDescription('Stages 1–7: accounts, discovery, invitations, chat, safety, devices and PostgreSQL notification jobs. FCM adapter and local simulation; real device delivery requires configuration.')
    .setVersion('0.8.0')
    .addBearerAuth()
    .build(), { operationIdFactory: (controller, method) => `${controller}_${method}` });
}

export async function createApp(config: AppConfig, logger?: LoggerService | false): Promise<NestExpressApplication> {
  const app = await NestFactory.create<NestExpressApplication>(AppModule.register(config), {
    bodyParser: false, ...(logger !== undefined ? { logger } : {}),
  });
  app.disable('x-powered-by');
  app.use((_request: Request, response: Response, next: NextFunction) => {
    const requestId = randomUUID();
    response.locals.requestId = requestId;
    response.setHeader('X-Request-Id', requestId);
    response.setHeader('Cache-Control', 'no-store');
    next();
  });
  app.use(helmet());
  app.enableCors({
    origin: config.corsOrigins.length ? config.corsOrigins : false,
    credentials: false, exposedHeaders: ['X-Request-Id'],
  });
  app.useBodyParser('json', { limit: '64kb' });
  app.setGlobalPrefix('api/v1', { exclude: [
    { path: 'health/live', method: RequestMethod.GET },
    { path: 'health/ready', method: RequestMethod.GET },
  ] });
  app.useGlobalPipes(new ValidationPipe({
    whitelist: true, forbidNonWhitelisted: true, transform: true,
    validationError: { target: false, value: false },
    exceptionFactory: (errors) => new BadRequestException({
      code: 'VALIDATION_ERROR', message: 'Invalid request',
      details: { fields: errors.map((error) => ({ field: error.property, code: 'INVALID_VALUE' })) },
    }),
  }));
  app.useGlobalFilters(new HttpErrorFilter());
  app.get(RealtimeService).attach(app.getHttpServer());
  if (config.docsEnabled) {
    SwaggerModule.setup('docs', app, createOpenApi(app), { jsonDocumentUrl: '/openapi.json' });
  }
  app.enableShutdownHooks();
  return app;
}
