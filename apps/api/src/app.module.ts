import { DynamicModule, Module } from '@nestjs/common';
import { APP_CONFIG, AppConfig } from './config/environment';
import { DatabaseService } from './database/database.service';
import { HealthController } from './health/health.controller';
import { AccountsController } from './accounts/accounts.controller';
import { AccountsService } from './accounts/accounts.service';
import { AuthGuard } from './accounts/auth.guard';
import { RateLimitService } from './accounts/rate-limit.service';
import { MailService } from './accounts/mail.service';
import { ProfilesService } from './profiles/profiles.service';
import { AvatarService } from './profiles/avatar.service';
import { ProfilesController, InterestsController, AvatarController } from './profiles/profiles.controller';
import { PresenceController } from './presence/presence.controller';
import { PresenceService } from './presence/presence.service';
import { DiscoveryController } from './discovery/discovery.controller';
import { DiscoveryService } from './discovery/discovery.service';
import { InvitationsController } from './invitations/invitations.controller';
import { InvitationsService } from './invitations/invitations.service';
import { RelationshipsService } from './invitations/relationships.service';
import { ChatController } from './chat/chat.controller';
import { ChatService } from './chat/chat.service';
import { RealtimeService } from './chat/realtime.service';
import { SafetyController } from './safety/safety.controller';
import { SafetyService } from './safety/safety.service';
import { DeviceController } from './notifications/device.controller';
import { DeviceService } from './notifications/device.service';
import { PushProvider } from './notifications/push.provider';
import { NotificationService } from './notifications/notification.service';

@Module({})
export class AppModule {
  static register(config: AppConfig): DynamicModule {
    return {
      module: AppModule,
      controllers: [HealthController, AccountsController, ProfilesController, InterestsController, AvatarController, PresenceController, DiscoveryController, InvitationsController,ChatController,SafetyController,DeviceController],
      providers: [{ provide: APP_CONFIG, useValue: config }, DatabaseService, AccountsService, AuthGuard,
        RateLimitService, MailService, ProfilesService, AvatarService, PresenceService, DiscoveryService, InvitationsService, RelationshipsService,ChatService,RealtimeService,SafetyService,DeviceService,PushProvider,NotificationService],
      exports: [APP_CONFIG, DatabaseService],
    };
  }
}
