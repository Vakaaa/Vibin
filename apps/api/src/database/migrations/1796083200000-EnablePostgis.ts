import { MigrationInterface, QueryRunner } from 'typeorm';

export class EnablePostgis1796083200000 implements MigrationInterface {
  name = 'EnablePostgis1796083200000';

  async up(queryRunner: QueryRunner): Promise<void> {
    await queryRunner.query('CREATE EXTENSION IF NOT EXISTS postgis WITH SCHEMA public');
    await queryRunner.query('CREATE SCHEMA IF NOT EXISTS vibin');
  }

  async down(queryRunner: QueryRunner): Promise<void> {
    // RESTRICT protects tables if someone tries to roll back out of order.
    await queryRunner.query('DROP SCHEMA IF EXISTS vibin RESTRICT');
    // Keep PostGIS: it may be managed/shared infrastructure, not owned by this migration.
  }
}
