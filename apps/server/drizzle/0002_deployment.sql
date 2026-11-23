CREATE TABLE "projects" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"user_id" uuid NOT NULL,
	"name" text NOT NULL,
	"repository_hint" text,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	"updated_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "projects_name_check" CHECK (char_length("projects"."name") > 0)
);
--> statement-breakpoint
CREATE TABLE "device_projects" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"user_id" uuid NOT NULL,
	"device_id" uuid NOT NULL,
	"project_id" uuid NOT NULL,
	"local_instance_id" uuid NOT NULL,
	"generation" text NOT NULL,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	"updated_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "device_projects_generation_check" CHECK ("device_projects"."generation" ~ '^(0|[1-9][0-9]*)$')
);
--> statement-breakpoint
CREATE TABLE "bindings" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"user_id" uuid NOT NULL,
	"asset_id" uuid NOT NULL,
	"scope" text NOT NULL,
	"project_id" uuid,
	"targets" jsonb NOT NULL,
	"revision_selector" jsonb NOT NULL,
	"enabled" boolean NOT NULL,
	"generation" text NOT NULL,
	"required_semantics" jsonb,
	"resolved_revision_id" uuid,
	"tombstoned_at" timestamp with time zone,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	"updated_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "bindings_scope_check" CHECK ("bindings"."scope" in ('user', 'project')),
	CONSTRAINT "bindings_generation_check" CHECK ("bindings"."generation" ~ '^(0|[1-9][0-9]*)$'),
	CONSTRAINT "bindings_scope_project_check" CHECK (("bindings"."scope" = 'project' and "bindings"."project_id" is not null) or ("bindings"."scope" = 'user' and "bindings"."project_id" is null))
);
--> statement-breakpoint
CREATE TABLE "device_subscriptions" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"user_id" uuid NOT NULL,
	"device_id" uuid NOT NULL,
	"binding_id" uuid NOT NULL,
	"local_instance_ids" uuid[] NOT NULL,
	"enabled" boolean NOT NULL,
	"generation" text NOT NULL,
	"tombstoned_at" timestamp with time zone,
	"updated_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "device_subscriptions_generation_check" CHECK ("device_subscriptions"."generation" ~ '^(0|[1-9][0-9]*)$'),
	CONSTRAINT "device_subscriptions_tombstone_check" CHECK ("device_subscriptions"."tombstoned_at" is null or "device_subscriptions"."enabled" = false)
);
--> statement-breakpoint
CREATE TABLE "agent_profiles" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"user_id" uuid NOT NULL,
	"device_id" uuid NOT NULL,
	"product" text NOT NULL,
	"surface" text NOT NULL,
	"version" text NOT NULL,
	"adapter_version" text NOT NULL,
	"generation" text NOT NULL,
	"support" text NOT NULL,
	"evidence" jsonb NOT NULL,
	"runtime_verified" boolean NOT NULL,
	"capabilities_digest" text,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	"updated_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "agent_profiles_generation_check" CHECK ("agent_profiles"."generation" ~ '^(0|[1-9][0-9]*)$'),
	CONSTRAINT "agent_profiles_product_check" CHECK ("agent_profiles"."product" in ('claude', 'grok', 'codex', 'antigravity')),
	CONSTRAINT "agent_profiles_support_check" CHECK ("agent_profiles"."support" in ('native', 'native_limited', 'unsupported', 'unknown')),
	CONSTRAINT "agent_profiles_capabilities_digest_check" CHECK ("agent_profiles"."capabilities_digest" is null or "agent_profiles"."capabilities_digest" ~ '^[0-9a-f]{64}$'),
	CONSTRAINT "agent_profiles_surface_check" CHECK (strpos("agent_profiles"."surface", '/') <> 1 and strpos("agent_profiles"."surface", chr(92)) = 0 and position('..' in "agent_profiles"."surface") = 0)
);
--> statement-breakpoint
CREATE TABLE "artifacts" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"user_id" uuid NOT NULL,
	"revision_id" uuid NOT NULL,
	"adapter_version" text NOT NULL,
	"profile_key" text NOT NULL,
	"digest" text NOT NULL,
	"object_key" text NOT NULL,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "artifacts_digest_check" CHECK ("artifacts"."digest" ~ '^[0-9a-f]{64}$'),
	CONSTRAINT "artifacts_object_key_check" CHECK ("artifacts"."object_key" like 'accounts/%' and position('..' in "artifacts"."object_key") = 0)
);
--> statement-breakpoint
CREATE TABLE "deployment_plans" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"user_id" uuid NOT NULL,
	"device_id" uuid NOT NULL,
	"local_instance_id" uuid NOT NULL,
	"plan_digest" text NOT NULL,
	"expires_at" timestamp with time zone NOT NULL,
	"owner_set_digest" text NOT NULL,
	"owner_set" jsonb NOT NULL,
	"target_group_id" text NOT NULL,
	"logical_root" text NOT NULL,
	"relative_path" text NOT NULL,
	"local_mapping_generation" text NOT NULL,
	"root_identity_digest" text NOT NULL,
	"generations" jsonb NOT NULL,
	"capability_snapshot_digest" text NOT NULL,
	"operations" jsonb NOT NULL,
	"diagnostics" jsonb NOT NULL,
	"execution_profiles" jsonb NOT NULL,
	"discovered_readers" jsonb DEFAULT '[]'::jsonb NOT NULL,
	"output_digest" text,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "deployment_plans_plan_digest_check" CHECK ("deployment_plans"."plan_digest" ~ '^[0-9a-f]{64}$'),
	CONSTRAINT "deployment_plans_owner_set_digest_check" CHECK ("deployment_plans"."owner_set_digest" ~ '^[0-9a-f]{64}$'),
	CONSTRAINT "deployment_plans_root_digest_check" CHECK ("deployment_plans"."root_identity_digest" ~ '^[0-9a-f]{64}$'),
	CONSTRAINT "deployment_plans_capability_digest_check" CHECK ("deployment_plans"."capability_snapshot_digest" ~ '^[0-9a-f]{64}$'),
	CONSTRAINT "deployment_plans_output_digest_check" CHECK ("deployment_plans"."output_digest" is null or "deployment_plans"."output_digest" ~ '^[0-9a-f]{64}$'),
	CONSTRAINT "deployment_plans_mapping_generation_check" CHECK ("deployment_plans"."local_mapping_generation" ~ '^(0|[1-9][0-9]*)$'),
	CONSTRAINT "deployment_plans_relative_path_check" CHECK (strpos("deployment_plans"."relative_path", '/') <> 1 and strpos("deployment_plans"."relative_path", chr(92)) = 0 and position('..' in "deployment_plans"."relative_path") = 0)
);
--> statement-breakpoint
CREATE TABLE "deployment_attempts" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"user_id" uuid NOT NULL,
	"plan_id" uuid NOT NULL,
	"device_id" uuid NOT NULL,
	"idempotency_key" text NOT NULL,
	"request_hash" text NOT NULL,
	"accepted_generations" jsonb NOT NULL,
	"start_before" timestamp with time zone NOT NULL,
	"phase" text NOT NULL,
	"writing_started" boolean DEFAULT false NOT NULL,
	"response" jsonb NOT NULL,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "deployment_attempts_request_hash_check" CHECK ("deployment_attempts"."request_hash" ~ '^[0-9a-f]{64}$'),
	CONSTRAINT "deployment_attempts_phase_check" CHECK ("deployment_attempts"."phase" in ('planned', 'queued', 'downloading', 'staged', 'applying', 'filesApplied', 'pendingReload', 'verified', 'conflict', 'failed', 'canceled', 'partiallyApplied', 'recoveryRequired'))
);
--> statement-breakpoint
CREATE TABLE "deployment_receipts" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"user_id" uuid NOT NULL,
	"plan_id" uuid NOT NULL,
	"operation_id" uuid NOT NULL,
	"attempt_id" uuid NOT NULL,
	"idempotency_key" text NOT NULL,
	"request_hash" text NOT NULL,
	"phase" text NOT NULL,
	"group_id" text NOT NULL,
	"owner_set_digest" text NOT NULL,
	"output_digest" text,
	"body" jsonb NOT NULL,
	"applied_at" timestamp with time zone NOT NULL,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "deployment_receipts_request_hash_check" CHECK ("deployment_receipts"."request_hash" ~ '^[0-9a-f]{64}$'),
	CONSTRAINT "deployment_receipts_owner_set_digest_check" CHECK ("deployment_receipts"."owner_set_digest" ~ '^[0-9a-f]{64}$'),
	CONSTRAINT "deployment_receipts_output_digest_check" CHECK ("deployment_receipts"."output_digest" is null or "deployment_receipts"."output_digest" ~ '^[0-9a-f]{64}$')
);
--> statement-breakpoint
CREATE TABLE "owner_observations" (
	"user_id" uuid NOT NULL,
	"device_id" uuid NOT NULL,
	"target_group_id" text NOT NULL,
	"owner_id" uuid NOT NULL,
	"observed_revision_id" uuid NOT NULL,
	"observed_digest" text NOT NULL,
	"observed_generation" text NOT NULL,
	"plan_id" uuid NOT NULL,
	"attempt_id" uuid NOT NULL,
	"receipt_id" uuid NOT NULL,
	"applied_at" timestamp with time zone NOT NULL,
	"management_state" text NOT NULL,
	"discovery_state" text NOT NULL,
	"discovery_source" text,
	"runtime_state" text NOT NULL,
	CONSTRAINT "owner_observations_pkey" PRIMARY KEY ("device_id", "target_group_id", "owner_id"),
	CONSTRAINT "owner_observations_digest_check" CHECK ("owner_observations"."observed_digest" ~ '^[0-9a-f]{64}$'),
	CONSTRAINT "owner_observations_generation_check" CHECK ("owner_observations"."observed_generation" ~ '^(0|[1-9][0-9]*)$'),
	CONSTRAINT "owner_observations_management_check" CHECK ("owner_observations"."management_state" in ('bound', 'unbound', 'conflict')),
	CONSTRAINT "owner_observations_discovery_check" CHECK ("owner_observations"."discovery_state" in ('expectedVisible', 'expectedNotVisible', 'unknown')),
	CONSTRAINT "owner_observations_runtime_check" CHECK ("owner_observations"."runtime_state" in ('notVerified', 'pendingReload', 'verified'))
);
--> statement-breakpoint
CREATE TABLE "sync_counters" (
	"user_id" uuid PRIMARY KEY NOT NULL,
	"cursor" text DEFAULT '0' NOT NULL,
	CONSTRAINT "sync_counters_cursor_check" CHECK ("sync_counters"."cursor" ~ '^(0|[1-9][0-9]*)$')
);
--> statement-breakpoint
CREATE TABLE "sync_changes" (
	"user_id" uuid NOT NULL,
	"sequence" text NOT NULL,
	"resource" text NOT NULL,
	"resource_id" uuid,
	"revision_id" uuid,
	"op" text NOT NULL,
	"occurred_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "sync_changes_pkey" PRIMARY KEY ("user_id", "sequence"),
	CONSTRAINT "sync_changes_sequence_check" CHECK ("sync_changes"."sequence" ~ '^(0|[1-9][0-9]*)$'),
	CONSTRAINT "sync_changes_op_check" CHECK ("sync_changes"."op" in ('upsert', 'delete')),
	CONSTRAINT "sync_changes_resource_check" CHECK ("sync_changes"."resource" in ('asset', 'revision', 'project', 'device', 'deviceProject', 'binding', 'deviceSubscription', 'agentProfile', 'artifact', 'deploymentPlan', 'deploymentReceipt', 'job', 'uploadSession', 'accessToken'))
);
--> statement-breakpoint
ALTER TABLE "projects" ADD CONSTRAINT "projects_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "device_projects" ADD CONSTRAINT "device_projects_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "device_projects" ADD CONSTRAINT "device_projects_device_id_devices_id_fk" FOREIGN KEY ("device_id") REFERENCES "public"."devices"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "device_projects" ADD CONSTRAINT "device_projects_project_id_projects_id_fk" FOREIGN KEY ("project_id") REFERENCES "public"."projects"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "bindings" ADD CONSTRAINT "bindings_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "bindings" ADD CONSTRAINT "bindings_asset_id_assets_id_fk" FOREIGN KEY ("asset_id") REFERENCES "public"."assets"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "bindings" ADD CONSTRAINT "bindings_project_id_projects_id_fk" FOREIGN KEY ("project_id") REFERENCES "public"."projects"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "bindings" ADD CONSTRAINT "bindings_resolved_revision_id_revisions_id_fk" FOREIGN KEY ("resolved_revision_id") REFERENCES "public"."revisions"("id") ON DELETE set null ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "device_subscriptions" ADD CONSTRAINT "device_subscriptions_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "device_subscriptions" ADD CONSTRAINT "device_subscriptions_device_id_devices_id_fk" FOREIGN KEY ("device_id") REFERENCES "public"."devices"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "device_subscriptions" ADD CONSTRAINT "device_subscriptions_binding_id_bindings_id_fk" FOREIGN KEY ("binding_id") REFERENCES "public"."bindings"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "agent_profiles" ADD CONSTRAINT "agent_profiles_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "agent_profiles" ADD CONSTRAINT "agent_profiles_device_id_devices_id_fk" FOREIGN KEY ("device_id") REFERENCES "public"."devices"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "artifacts" ADD CONSTRAINT "artifacts_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "artifacts" ADD CONSTRAINT "artifacts_revision_id_revisions_id_fk" FOREIGN KEY ("revision_id") REFERENCES "public"."revisions"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "deployment_plans" ADD CONSTRAINT "deployment_plans_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "deployment_plans" ADD CONSTRAINT "deployment_plans_device_id_devices_id_fk" FOREIGN KEY ("device_id") REFERENCES "public"."devices"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "deployment_attempts" ADD CONSTRAINT "deployment_attempts_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "deployment_attempts" ADD CONSTRAINT "deployment_attempts_plan_id_deployment_plans_id_fk" FOREIGN KEY ("plan_id") REFERENCES "public"."deployment_plans"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "deployment_attempts" ADD CONSTRAINT "deployment_attempts_device_id_devices_id_fk" FOREIGN KEY ("device_id") REFERENCES "public"."devices"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "deployment_receipts" ADD CONSTRAINT "deployment_receipts_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "deployment_receipts" ADD CONSTRAINT "deployment_receipts_plan_id_deployment_plans_id_fk" FOREIGN KEY ("plan_id") REFERENCES "public"."deployment_plans"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "deployment_receipts" ADD CONSTRAINT "deployment_receipts_attempt_id_deployment_attempts_id_fk" FOREIGN KEY ("attempt_id") REFERENCES "public"."deployment_attempts"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "owner_observations" ADD CONSTRAINT "owner_observations_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "owner_observations" ADD CONSTRAINT "owner_observations_device_id_devices_id_fk" FOREIGN KEY ("device_id") REFERENCES "public"."devices"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "sync_counters" ADD CONSTRAINT "sync_counters_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
ALTER TABLE "sync_changes" ADD CONSTRAINT "sync_changes_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE cascade ON UPDATE no action;
--> statement-breakpoint
CREATE INDEX "projects_user_idx" ON "projects" USING btree ("user_id");
--> statement-breakpoint
CREATE UNIQUE INDEX "device_projects_device_instance_uidx" ON "device_projects" USING btree ("device_id", "local_instance_id");
--> statement-breakpoint
CREATE INDEX "device_projects_user_idx" ON "device_projects" USING btree ("user_id");
--> statement-breakpoint
CREATE INDEX "bindings_user_asset_idx" ON "bindings" USING btree ("user_id", "asset_id");
--> statement-breakpoint
CREATE UNIQUE INDEX "device_subscriptions_device_binding_uidx" ON "device_subscriptions" USING btree ("device_id", "binding_id");
--> statement-breakpoint
CREATE INDEX "device_subscriptions_user_idx" ON "device_subscriptions" USING btree ("user_id");
--> statement-breakpoint
CREATE UNIQUE INDEX "agent_profiles_device_product_surface_uidx" ON "agent_profiles" USING btree ("device_id", "product", "surface");
--> statement-breakpoint
CREATE INDEX "artifacts_revision_idx" ON "artifacts" USING btree ("revision_id");
--> statement-breakpoint
CREATE UNIQUE INDEX "artifacts_object_key_uidx" ON "artifacts" USING btree ("object_key");
--> statement-breakpoint
CREATE INDEX "deployment_plans_device_idx" ON "deployment_plans" USING btree ("device_id", "created_at");
--> statement-breakpoint
CREATE UNIQUE INDEX "deployment_attempts_user_key_uidx" ON "deployment_attempts" USING btree ("user_id", "idempotency_key");
--> statement-breakpoint
CREATE INDEX "deployment_attempts_plan_idx" ON "deployment_attempts" USING btree ("plan_id");
--> statement-breakpoint
CREATE UNIQUE INDEX "deployment_receipts_user_key_uidx" ON "deployment_receipts" USING btree ("user_id", "idempotency_key");
--> statement-breakpoint
CREATE INDEX "sync_changes_user_sequence_idx" ON "sync_changes" USING btree ("user_id", "sequence");
