import { HttpException } from '@nestjs/common';

export function apiError(status: number, code: string, message: string, details: Record<string, unknown> = {}): HttpException {
  return new HttpException({ code, message, details }, status);
}
