import { createHash } from 'node:crypto';
import type { BigIntStats } from 'node:fs';
import { open, stat } from 'node:fs/promises';
import { join } from 'node:path';
import { HttpStatus, Injectable } from '@nestjs/common';
import { plainToInstance } from 'class-transformer';
import { validateSync } from 'class-validator';
import type { Response } from 'express';

import { rateSubjectOf } from 'src/common/client_ip';
import { RateLimiter } from 'src/common/redis/redis.module';
import { RelayCode, RelayError } from 'src/common/relay_error';
import * as limits from 'src/common/relay_limits';
import { env } from 'src/config/env';
import { SignedEnvelopeDto } from './app_release.dto';

const missingFile = () => new RelayError(RelayCode.releaseNotFound, HttpStatus.NOT_FOUND, '文件不存在');

@Injectable()
export class EduDistributionService {
  private cache?: { identity: string; bytes: Buffer; etag: string };
  private downloads = 0;
  constructor(private readonly limiter: RateLimiter) {}

  private async checkRate(ip: string, scope: string, limit: number) {
    const retryAfter = await this.limiter.hit(scope, rateSubjectOf(ip), limit, 3600);
    if (retryAfter !== null) throw new RelayError(RelayCode.rateLimited, HttpStatus.TOO_MANY_REQUESTS, '请求过于频繁', { retryAfter });
  }

  private matchesEtag(known: string | undefined, etag: string): boolean {
    if (known === undefined) return false;
    return known.split(',').some((item) => item.trim().replace(/^W\//, '') === etag);
  }

  private identityOf(info: BigIntStats): string {
    return [info.dev, info.ino, info.ctimeNs, info.mtimeNs, info.size].join('/');
  }

  async catalog(ip: string, known: string | undefined, response: Response): Promise<void> {
    const filePath = join(env().releasesDir, 'edu/catalog.json');
    if (known !== undefined && this.cache !== undefined) {
      const info = await stat(filePath, { bigint: true }).catch((error: NodeJS.ErrnoException) => {
        if (error.code === 'ENOENT') {
          this.cache = undefined;
          return null;
        }
        throw error;
      });
      if (
        info !== null &&
        info.isFile() &&
        info.size <= limits.eduCatalogFileMaxBytes &&
        this.cache.identity === this.identityOf(info) &&
        this.matchesEtag(known, this.cache.etag)
      ) {
        response.setHeader('ETag', this.cache.etag);
        response.status(HttpStatus.NOT_MODIFIED).end();
        return;
      }
    }
    await this.checkRate(ip, 'edu_catalog', limits.eduCatalogPerHour);
    const handle = await open(filePath, 'r').catch((error: NodeJS.ErrnoException) => {
      if (error.code === 'ENOENT') throw missingFile();
      throw error;
    });
    try {
      // 发布端用 rename 替换。用同一个打开文件核对元数据、读取内容，ETag 始终对应这一份字节。
      const info = await handle.stat({ bigint: true });
      if (!info.isFile() || info.size > limits.eduCatalogFileMaxBytes) throw new Error('教务目录文件大小不合格');
      const identity = this.identityOf(info);
      let entry = this.cache;
      if (entry?.identity !== identity) {
        const bytes = await handle.readFile();
        if (bytes.length > limits.eduCatalogFileMaxBytes) throw new Error('教务目录文件过大');
        const value: unknown = JSON.parse(bytes.toString('utf8'));
        if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error('教务目录信封格式错误');
        const dto = plainToInstance(SignedEnvelopeDto, value);
        if (validateSync(dto, { whitelist: true, forbidNonWhitelisted: true }).length) throw new Error('教务目录信封格式错误');
        entry = { identity, bytes, etag: '"' + createHash('sha256').update(bytes).digest('hex') + '"' };
        this.cache = entry;
      }
      response.setHeader('ETag', entry.etag);
      if (this.matchesEtag(known, entry.etag)) {
        response.status(HttpStatus.NOT_MODIFIED).end();
        return;
      }
      response.type('application/json').send(entry.bytes);
    } finally {
      await handle.close();
    }
  }

  async send(ip: string, file: string, response: Response): Promise<void> {
    await this.checkRate(ip, 'edu_plugin', limits.eduPluginPerHour);
    if (this.downloads >= limits.eduPluginDownloadsPerInstance) {
      throw new RelayError(RelayCode.rateLimited, HttpStatus.SERVICE_UNAVAILABLE, '同时下载的人太多', { retryAfter: 60 });
    }
    const root = join(env().releasesDir, 'edu/plugins');
    this.downloads++;
    try {
      const info = await stat(join(root, file));
      if (!info.isFile() || info.size > limits.eduPluginFileMaxBytes) throw new Error('教务插件文件大小不合格');
      if (response.destroyed) return;
      await new Promise<void>((resolve, reject) => response.sendFile(file, {
        root, dotfiles: 'deny', end: limits.eduPluginFileMaxBytes - 1, headers: { 'Content-Type': 'application/octet-stream' },
      }, error => error ? reject(error) : resolve()));
    } catch (error) {
      if (response.destroyed || response.headersSent) return;
      if ((error as NodeJS.ErrnoException).code === 'ENOENT') throw missingFile();
      throw error;
    } finally {
      this.downloads--;
    }
  }
}
