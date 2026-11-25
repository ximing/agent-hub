ALTER TABLE "assets" ADD COLUMN "storage_mode" text DEFAULT 'hosted' NOT NULL;--> statement-breakpoint
ALTER TABLE "assets" ADD COLUMN "external_reference" jsonb;--> statement-breakpoint
CREATE INDEX "assets_user_storage_mode_idx" ON "assets" USING btree ("user_id","storage_mode");--> statement-breakpoint
ALTER TABLE "assets" ADD CONSTRAINT "assets_storage_mode_check" CHECK ("assets"."storage_mode" in ('hosted', 'externalReference'));--> statement-breakpoint
ALTER TABLE "assets" ADD CONSTRAINT "assets_external_reference_consistency_check" CHECK ((
      ("assets"."storage_mode" = 'hosted' AND "assets"."external_reference" IS NULL)
      OR ("assets"."storage_mode" = 'externalReference' AND "assets"."external_reference" IS NOT NULL
        AND "assets"."kind" = 'skill' AND "assets"."head_revision_id" IS NULL)
    ));