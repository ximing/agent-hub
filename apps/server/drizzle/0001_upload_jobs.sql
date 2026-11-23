CREATE TABLE "idempotency_keys" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"user_id" uuid NOT NULL,
	"operation" text NOT NULL,
	"idempotency_key" text NOT NULL,
	"request_hash" text NOT NULL,
	"response" jsonb NOT NULL,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "idempotency_keys_request_hash_check" CHECK ("idempotency_keys"."request_hash" ~ '^[0-9a-f]{64}$')
);
--> statement-breakpoint
CREATE TABLE "jobs" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"user_id" uuid NOT NULL,
	"type" text NOT NULL,
	"status" text DEFAULT 'pending' NOT NULL,
	"payload" jsonb NOT NULL,
	"attempts" integer DEFAULT 0 NOT NULL,
	"run_at" timestamp with time zone DEFAULT now() NOT NULL,
	"lease_id" uuid,
	"last_error" text,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	"updated_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "jobs_type_check" CHECK ("jobs"."type" in ('verify_upload', 'compile_artifact', 'reconcile_bindings', 'cleanup_objects')),
	CONSTRAINT "jobs_status_check" CHECK ("jobs"."status" in ('pending', 'running', 'succeeded', 'failed'))
);
--> statement-breakpoint
CREATE TABLE "upload_sessions" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"user_id" uuid NOT NULL,
	"asset_id" uuid NOT NULL,
	"state" text NOT NULL,
	"base_revision_id" uuid,
	"content_digest" text NOT NULL,
	"byte_length" integer NOT NULL,
	"file_count" integer NOT NULL,
	"content" jsonb NOT NULL,
	"staging_key" text NOT NULL,
	"revision_id" uuid,
	"job_id" uuid,
	"published_key" text,
	"expires_at" timestamp with time zone NOT NULL,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	"updated_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "upload_sessions_state_check" CHECK ("upload_sessions"."state" in ('open', 'validating', 'published', 'failed', 'expired')),
	CONSTRAINT "upload_sessions_digest_check" CHECK ("upload_sessions"."content_digest" ~ '^[0-9a-f]{64}$'),
	CONSTRAINT "upload_sessions_byte_length_check" CHECK ("upload_sessions"."byte_length" > 0 and "upload_sessions"."byte_length" <= 33554432),
	CONSTRAINT "upload_sessions_file_count_check" CHECK ("upload_sessions"."file_count" > 0 and "upload_sessions"."file_count" <= 200),
	CONSTRAINT "upload_sessions_staging_key_check" CHECK ("upload_sessions"."staging_key" like 'staging/%/%/source.bundle')
);
--> statement-breakpoint
ALTER TABLE "idempotency_keys" ADD CONSTRAINT "idempotency_keys_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "jobs" ADD CONSTRAINT "jobs_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "upload_sessions" ADD CONSTRAINT "upload_sessions_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "upload_sessions" ADD CONSTRAINT "upload_sessions_asset_id_assets_id_fk" FOREIGN KEY ("asset_id") REFERENCES "public"."assets"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "upload_sessions" ADD CONSTRAINT "upload_sessions_job_id_jobs_id_fk" FOREIGN KEY ("job_id") REFERENCES "public"."jobs"("id") ON DELETE set null ON UPDATE no action;--> statement-breakpoint
CREATE UNIQUE INDEX "idempotency_keys_user_op_key_uidx" ON "idempotency_keys" USING btree ("user_id","operation","idempotency_key");--> statement-breakpoint
CREATE INDEX "jobs_status_run_at_idx" ON "jobs" USING btree ("status","run_at");--> statement-breakpoint
CREATE INDEX "jobs_user_idx" ON "jobs" USING btree ("user_id");--> statement-breakpoint
CREATE UNIQUE INDEX "upload_sessions_staging_key_uidx" ON "upload_sessions" USING btree ("staging_key");--> statement-breakpoint
CREATE UNIQUE INDEX "upload_sessions_revision_uidx" ON "upload_sessions" USING btree ("revision_id") WHERE "upload_sessions"."revision_id" is not null;--> statement-breakpoint
CREATE UNIQUE INDEX "upload_sessions_job_uidx" ON "upload_sessions" USING btree ("job_id") WHERE "upload_sessions"."job_id" is not null;--> statement-breakpoint
CREATE INDEX "upload_sessions_user_idx" ON "upload_sessions" USING btree ("user_id");--> statement-breakpoint
CREATE UNIQUE INDEX "revisions_source_object_key_uidx" ON "revisions" USING btree ("source_object_key") WHERE "revisions"."source_object_key" is not null;