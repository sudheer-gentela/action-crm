--
-- PostgreSQL database dump
--

\restrict cwUnHIHyDlcJhYgq77zytULiotmlownl2dxwnFhlONQJpK6U7Bn8180bdncSQrN

-- Dumped from database version 17.11 (Debian 17.11-1.pgdg13+2)
-- Dumped by pg_dump version 18.1

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: pavan_preview; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA pavan_preview;


--
-- Name: stg; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA stg;


--
-- Name: uuid-ossp; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA public;


--
-- Name: EXTENSION "uuid-ossp"; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON EXTENSION "uuid-ossp" IS 'generate universally unique identifiers (UUIDs)';


--
-- Name: boq_progress_append_only(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.boq_progress_append_only() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  -- Unreachable while the trigger below is UPDATE-only; kept so that
  -- re-attaching DELETE cannot resurrect the cascade deadlock.
  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;

  RAISE EXCEPTION 'boq_progress is append-only: entry % cannot be edited. Post a reversing entry.', OLD.id;
END $$;


--
-- Name: clear_session_media_ref(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.clear_session_media_ref() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  IF NEW.session_media_ref IS NOT NULL
     AND NEW.media_status IN ('stored', 'expired', 'removed') THEN
    NEW.session_media_ref := NULL;
  END IF;
  RETURN NEW;
END;
$$;


--
-- Name: FUNCTION clear_session_media_ref(); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.clear_session_media_ref() IS 'Drops the mediaKey once the attachment is stored, expired or removed. The key only needs to outlive the download; keeping it afterwards is a decryption key at rest with no remaining purpose.';


--
-- Name: close_daily_work_items_for_play(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.close_daily_work_items_for_play() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  -- Statement-level no-ops are common on this table: due-date shifts,
  -- sort_order rewrites and baseline promotion all UPDATE rows without
  -- touching status. AFTER UPDATE OF status still fires for those if the
  -- column is in the SET list at all, so the comparison is what actually
  -- decides.
  IF NEW.status IS NOT DISTINCT FROM OLD.status THEN
    RETURN NULL;
  END IF;

  IF NEW.status NOT IN ('completed', 'skipped', 'cancelled') THEN
    RETURN NULL;
  END IF;

  UPDATE public.daily_work_items
     SET status     = CASE WHEN NEW.status = 'completed'
                           THEN 'completed' ELSE 'dropped' END,
         closed_at  = now(),
         updated_at = now()
   WHERE play_instance_id = NEW.id
     AND org_id = NEW.org_id
     AND status NOT IN ('completed', 'dropped');

  RETURN NULL;
END $$;


--
-- Name: close_daily_work_items_for_project(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.close_daily_work_items_for_project() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  IF NOT (
       (NEW.status IN ('completed', 'cancelled')
        AND NEW.status IS DISTINCT FROM OLD.status)
    OR (NEW.retired_at IS NOT NULL AND OLD.retired_at IS NULL)
  ) THEN
    RETURN NULL;
  END IF;

  UPDATE public.daily_work_items i
     SET status     = CASE WHEN NEW.status = 'completed'
                           THEN 'completed' ELSE 'dropped' END,
         closed_at  = now(),
         updated_at = now()
   WHERE i.org_id = NEW.org_id
     AND i.play_instance_id IS NOT NULL
     AND i.status NOT IN ('completed', 'dropped')
     AND EXISTS (
           SELECT 1 FROM public.project_play_instances p
            WHERE p.id = i.play_instance_id
              AND p.handover_id = NEW.id
              AND p.org_id = NEW.org_id);

  RETURN NULL;
END $$;


--
-- Name: fn_sync_deal_stage_type(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fn_sync_deal_stage_type() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  SELECT stage_type INTO NEW.stage_type
  FROM pipeline_stages
  WHERE org_id = NEW.org_id
    AND pipeline = 'sales'
    AND key = NEW.stage
  LIMIT 1;
  RETURN NEW;
END;
$$;


--
-- Name: play_evidence_immutable(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.play_evidence_immutable() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  -- Unreachable while the trigger is UPDATE-only (2026_121); kept so that
  -- re-attaching DELETE cannot resurrect the cascade deadlock.
  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;

  -- Referential detach: a cited WhatsApp message, Teams message or an
  -- accepted file is going away and its FK is SET NULL. Permitted for the
  -- link columns only, and only in the set -> NULL direction, so this
  -- cannot be used to launder an edit. See 2026_121 for the full reasoning.
  IF ( (OLD.whatsapp_message_id IS NOT NULL AND NEW.whatsapp_message_id IS NULL
        AND NEW.storage_file_id     IS NOT DISTINCT FROM OLD.storage_file_id
        AND NEW.msteams_message_id  IS NOT DISTINCT FROM OLD.msteams_message_id)
    OR (OLD.storage_file_id     IS NOT NULL AND NEW.storage_file_id     IS NULL
        AND NEW.whatsapp_message_id IS NOT DISTINCT FROM OLD.whatsapp_message_id
        AND NEW.msteams_message_id  IS NOT DISTINCT FROM OLD.msteams_message_id)
    OR (OLD.msteams_message_id  IS NOT NULL AND NEW.msteams_message_id  IS NULL
        AND NEW.whatsapp_message_id IS NOT DISTINCT FROM OLD.whatsapp_message_id
        AND NEW.storage_file_id     IS NOT DISTINCT FROM OLD.storage_file_id) )
     AND NEW.id                       IS NOT DISTINCT FROM OLD.id
     AND NEW.org_id                   IS NOT DISTINCT FROM OLD.org_id
     AND NEW.project_play_instance_id IS NOT DISTINCT FROM OLD.project_play_instance_id
     AND NEW.daily_work_entry_id      IS NOT DISTINCT FROM OLD.daily_work_entry_id
     AND NEW.channel                  IS NOT DISTINCT FROM OLD.channel
     AND NEW.snapshot_body            IS NOT DISTINCT FROM OLD.snapshot_body
     AND NEW.snapshot_sender          IS NOT DISTINCT FROM OLD.snapshot_sender
     AND NEW.snapshot_sent_at         IS NOT DISTINCT FROM OLD.snapshot_sent_at
     AND NEW.snapshot_thread_id       IS NOT DISTINCT FROM OLD.snapshot_thread_id
     AND NEW.snapshot_file_name       IS NOT DISTINCT FROM OLD.snapshot_file_name
     AND NEW.snapshot_mime_type       IS NOT DISTINCT FROM OLD.snapshot_mime_type
     AND NEW.snapshot_file_size       IS NOT DISTINCT FROM OLD.snapshot_file_size
     AND NEW.snapshot_web_url         IS NOT DISTINCT FROM OLD.snapshot_web_url
     AND NEW.note                     IS NOT DISTINCT FROM OLD.note
     AND NEW.accepted_by              IS NOT DISTINCT FROM OLD.accepted_by
     AND NEW.accepted_at              IS NOT DISTINCT FROM OLD.accepted_at
     AND NEW.revoked_at               IS NOT DISTINCT FROM OLD.revoked_at
     AND NEW.revoked_by               IS NOT DISTINCT FROM OLD.revoked_by
     AND NEW.revoke_reason            IS NOT DISTINCT FROM OLD.revoke_reason
  THEN
    RETURN NEW;
  END IF;

  IF OLD.revoked_at IS NOT NULL THEN
    RAISE EXCEPTION 'play_evidence % is already revoked and cannot be changed', OLD.id;
  END IF;

  IF NEW.revoked_at IS NULL THEN
    RAISE EXCEPTION 'play_evidence % is immutable; the only permitted update is a revocation', OLD.id;
  END IF;

  IF NEW.id                          IS DISTINCT FROM OLD.id
     OR NEW.org_id                   IS DISTINCT FROM OLD.org_id
     OR NEW.project_play_instance_id IS DISTINCT FROM OLD.project_play_instance_id
     OR NEW.daily_work_entry_id      IS DISTINCT FROM OLD.daily_work_entry_id
     OR NEW.channel                  IS DISTINCT FROM OLD.channel
     OR NEW.whatsapp_message_id      IS DISTINCT FROM OLD.whatsapp_message_id
     OR NEW.msteams_message_id       IS DISTINCT FROM OLD.msteams_message_id
     OR NEW.storage_file_id          IS DISTINCT FROM OLD.storage_file_id
     OR NEW.snapshot_body            IS DISTINCT FROM OLD.snapshot_body
     OR NEW.snapshot_sender          IS DISTINCT FROM OLD.snapshot_sender
     OR NEW.snapshot_sent_at         IS DISTINCT FROM OLD.snapshot_sent_at
     OR NEW.snapshot_thread_id       IS DISTINCT FROM OLD.snapshot_thread_id
     OR NEW.snapshot_file_name       IS DISTINCT FROM OLD.snapshot_file_name
     OR NEW.snapshot_mime_type       IS DISTINCT FROM OLD.snapshot_mime_type
     OR NEW.snapshot_file_size       IS DISTINCT FROM OLD.snapshot_file_size
     OR NEW.snapshot_web_url         IS DISTINCT FROM OLD.snapshot_web_url
     OR NEW.note                     IS DISTINCT FROM OLD.note
     OR NEW.accepted_by              IS DISTINCT FROM OLD.accepted_by
     OR NEW.accepted_at              IS DISTINCT FROM OLD.accepted_at
  THEN
    RAISE EXCEPTION 'play_evidence % is immutable; only the revocation fields may be set', OLD.id;
  END IF;

  RETURN NEW;
END $$;


--
-- Name: play_notes_append_only(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.play_notes_append_only() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  IF OLD.deleted_at IS NOT NULL THEN
    RAISE EXCEPTION 'play_note % is already deleted and cannot be changed', OLD.id;
  END IF;

  IF NEW.deleted_at IS NULL THEN
    RAISE EXCEPTION 'play_note % is append-only; the only permitted update is a deletion. Post a correcting note instead.', OLD.id;
  END IF;

  IF NEW.id                          IS DISTINCT FROM OLD.id
     OR NEW.org_id                   IS DISTINCT FROM OLD.org_id
     OR NEW.project_play_instance_id IS DISTINCT FROM OLD.project_play_instance_id
     OR NEW.daily_work_entry_id      IS DISTINCT FROM OLD.daily_work_entry_id
     OR NEW.author_id                IS DISTINCT FROM OLD.author_id
     OR NEW.body                     IS DISTINCT FROM OLD.body
     OR NEW.note_type                IS DISTINCT FROM OLD.note_type
     OR NEW.is_internal              IS DISTINCT FROM OLD.is_internal
     OR NEW.created_at               IS DISTINCT FROM OLD.created_at
  THEN
    RAISE EXCEPTION 'play_note % is immutable; only deleted_at and deleted_by may be set', OLD.id;
  END IF;

  RETURN NEW;
END $$;


--
-- Name: project_stages_touch(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.project_stages_touch() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;


--
-- Name: prospect_notes_reject_update(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.prospect_notes_reject_update() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  RAISE EXCEPTION 'prospect_notes is append-only — entries cannot be modified (id=%)', OLD.id
    USING ERRCODE = 'raise_exception';
END;
$$;


--
-- Name: protect_play_owner_assignee(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.protect_play_owner_assignee() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.project_play_instances p
     WHERE p.id = OLD.instance_id
       AND p.owner_user_id = OLD.user_id
  ) THEN
    RAISE EXCEPTION
      'Cannot unassign the owner of a task. Change the owner first.'
      USING ERRCODE = 'restrict_violation';
  END IF;
  RETURN OLD;
END $$;


--
-- Name: reject_frozen_mutation(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.reject_frozen_mutation() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        IF OLD.status = 'frozen' THEN
            RAISE EXCEPTION 'Row % in % is frozen and cannot be deleted', OLD.id, TG_TABLE_NAME
                USING ERRCODE = 'raise_exception';
        END IF;
        RETURN OLD;
    END IF;

    -- UPDATE
    IF OLD.status = 'frozen' THEN
        RAISE EXCEPTION 'Row % in % is frozen and cannot be modified', OLD.id, TG_TABLE_NAME
            USING ERRCODE = 'raise_exception';
    END IF;
    NEW.updated_at := NOW();
    RETURN NEW;
END;
$$;


--
-- Name: reschedule_go_live_anchored_plays(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.reschedule_go_live_anchored_plays() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
  delta_days integer;
BEGIN
  -- Go-live cleared or still unset: leave existing dates untouched.
  IF NEW.go_live_date IS NULL THEN
    RETURN NEW;
  END IF;

  -- First-time set (NULL -> date): schedule anchored instances from scratch,
  -- using each play's signed offset (e.g. -14 => go_live minus 14 days). A delta
  -- shift cannot work from a NULL baseline, so compute the absolute date here.
  IF OLD.go_live_date IS NULL THEN
    UPDATE public.deal_play_instances dpi
       SET due_date   = NEW.go_live_date + COALESCE(pp.due_offset_days, 0),
           updated_at = now()
      FROM public.playbook_plays pp
     WHERE pp.id          = dpi.play_id
       AND dpi.org_id     = NEW.org_id
       AND dpi.due_anchor = 'go_live'
       AND dpi.status NOT IN ('completed', 'skipped')
       AND dpi.id IN (
         SELECT shp.play_instance_id
           FROM public.sales_handover_plays shp
          WHERE shp.handover_id = NEW.id
       );
    RETURN NEW;
  END IF;

  -- No effective change.
  IF NEW.go_live_date = OLD.go_live_date THEN
    RETURN NEW;
  END IF;

  -- Subsequent move (date -> date): shift already-scheduled dates by the delta,
  -- preserving any per-instance adjustments. (Unchanged from 2026_64.)
  delta_days := NEW.go_live_date - OLD.go_live_date;

  UPDATE public.deal_play_instances dpi
     SET due_date   = dpi.due_date + delta_days,
         updated_at = now()
   WHERE dpi.org_id     = NEW.org_id
     AND dpi.due_anchor = 'go_live'
     AND dpi.due_date IS NOT NULL
     AND dpi.status NOT IN ('completed', 'skipped')
     AND dpi.id IN (
       SELECT shp.play_instance_id
         FROM public.sales_handover_plays shp
        WHERE shp.handover_id = NEW.id
     );

  RETURN NEW;
END;
$$;


--
-- Name: seed_sla_defaults(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.seed_sla_defaults(p_org_id integer) RETURNS void
    LANGUAGE plpgsql
    AS $$
BEGIN
  INSERT INTO sla_tiers (org_id, name, description, response_target_hours, resolution_target_hours, sort_order)
  VALUES
    (p_org_id, 'Platinum', 'Enterprise / highest-touch accounts',          1,  8, 0),
    (p_org_id, 'Gold',     'Mid-market standard coverage',                 4, 24, 1),
    (p_org_id, 'Standard', 'Self-serve / SMB baseline',                    8, 48, 2)
  ON CONFLICT (org_id, name) DO NOTHING;
END;
$$;


--
-- Name: set_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$;


--
-- Name: sync_action_completed(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_action_completed() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    -- An explicit completed = true wins and drags status with it. Cannot have
    -- come from the column default (false), so it is always intentional.
    IF NEW.completed IS TRUE AND NEW.status IS DISTINCT FROM 'completed' THEN
      NEW.status := 'completed';
    ELSE
      NEW.completed := (NEW.status = 'completed');
    END IF;
  ELSE
    -- UPDATE OF status — status is authoritative, unchanged from 2026_70.
    NEW.completed := (NEW.status = 'completed');
  END IF;

  IF NEW.status = 'completed' THEN
    -- Stamp only if absent, so an imported completion date is preserved rather
    -- than being overwritten with now().
    IF NEW.completed_at IS NULL THEN
      NEW.completed_at := now();
    END IF;
  ELSE
    -- problem 2: leaving these set makes a reopened action read as completed to
    -- anything keyed on completed_at (e.g. ACTION_STATE_CASE).
    NEW.completed_at := NULL;
    NEW.completed_by := NULL;
  END IF;

  RETURN NEW;
END;
$$;


--
-- Name: FUNCTION sync_action_completed(); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.sync_action_completed() IS 'Keeps actions.completed / completed_at in step with actions.status. status is authoritative on UPDATE; on INSERT an explicit completed = true promotes status to completed so imported finished work survives. completed_at is preserved if supplied, stamped if absent, cleared on reopen. As of 2026_70c.';


--
-- Name: sync_play_owner_assignee(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_play_owner_assignee() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  IF NEW.owner_user_id IS NULL THEN
    RETURN NULL;
  END IF;

  -- UPDATE fires on any statement naming owner_user_id in its SET list,
  -- including the many that rewrite it to the value it already held.
  -- The comparison, not the trigger event, is what decides.
  IF TG_OP = 'UPDATE' AND NEW.owner_user_id IS NOT DISTINCT FROM OLD.owner_user_id THEN
    RETURN NULL;
  END IF;

  INSERT INTO public.project_play_assignees (instance_id, user_id, assigned_by)
  VALUES (NEW.id, NEW.owner_user_id, NEW.owner_user_id)
  ON CONFLICT (instance_id, user_id) DO NOTHING;

  RETURN NULL;
END $$;


--
-- Name: touch_sales_handover_commitments(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.touch_sales_handover_commitments() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;


--
-- Name: touch_whatsapp_thread_window(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.touch_whatsapp_thread_window() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  IF NEW.direction = 'inbound' THEN
    UPDATE public.whatsapp_threads
       SET last_inbound_at   = COALESCE(NEW.sent_at, NEW.created_at),
           window_expires_at = COALESCE(NEW.sent_at, NEW.created_at) + interval '24 hours',
           updated_at        = now()
     WHERE id = NEW.thread_id;
  ELSE
    UPDATE public.whatsapp_threads
       SET last_outbound_at = COALESCE(NEW.sent_at, NEW.created_at),
           updated_at       = now()
     WHERE id = NEW.thread_id;
  END IF;
  RETURN NEW;
END;
$$;


--
-- Name: trg_linkedin_profiles_set_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.trg_linkedin_profiles_set_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  NEW.updated_at = CURRENT_TIMESTAMP;
  RETURN NEW;
END;
$$;


--
-- Name: trg_prospects_inherit_campaign_client(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.trg_prospects_inherit_campaign_client() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
  v_client_id integer;
BEGIN
  -- Only act when the prospect is being placed into a campaign and does not
  -- already belong to a client. Set-if-null; never overwrite; never clear.
  IF NEW.campaign_id IS NOT NULL AND NEW.client_id IS NULL THEN
    SELECT client_id
      INTO v_client_id
      FROM prospecting_campaigns
     WHERE id     = NEW.campaign_id
       AND org_id = NEW.org_id;          -- org-checked: no cross-org leak

    IF v_client_id IS NOT NULL THEN
      NEW.client_id := v_client_id;
    END IF;
  END IF;

  RETURN NEW;
END;
$$;


--
-- Name: trg_straps_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.trg_straps_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$$;


--
-- Name: update_entity_custom_fields_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.update_entity_custom_fields_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$$;


--
-- Name: update_updated_at_column(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.update_updated_at_column() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: contact_custom_attrs; Type: TABLE; Schema: stg; Owner: -
--

CREATE TABLE stg.contact_custom_attrs (
    doc jsonb
);


--
-- Name: contact_tags; Type: VIEW; Schema: pavan_preview; Owner: -
--

CREATE VIEW pavan_preview.contact_tags AS
 SELECT ((doc -> 'user_id'::text) ->> '$oid'::text) AS mongo_user_id,
    ((doc -> 'contact_id'::text) ->> '$oid'::text) AS contact_id,
    jsonb_array_elements_text(COALESCE((doc -> 'tags'::text), '[]'::jsonb)) AS tag
   FROM stg.contact_custom_attrs
  WHERE (jsonb_typeof((doc -> 'tags'::text)) = 'array'::text);


--
-- Name: contacts; Type: TABLE; Schema: stg; Owner: -
--

CREATE TABLE stg.contacts (
    doc jsonb
);


--
-- Name: contacts; Type: VIEW; Schema: pavan_preview; Owner: -
--

CREATE VIEW pavan_preview.contacts AS
 SELECT ((doc -> '_id'::text) ->> '$oid'::text) AS contact_id,
    NULLIF((doc ->> 'first_name'::text), ''::text) AS first_name,
    NULLIF((doc ->> 'last_name'::text), ''::text) AS last_name,
    lower(NULLIF((doc ->> 'email'::text), ''::text)) AS email,
    NULLIF((doc ->> 'linkedin_profile_url'::text), ''::text) AS linkedin_url,
    (((doc -> 'current_jobs'::text) -> 0) ->> 'title'::text) AS current_title,
    (((doc -> 'current_jobs'::text) -> 0) ->> 'company_name'::text) AS current_company
   FROM stg.contacts;


--
-- Name: pavan_preview_data; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.pavan_preview_data (
    mongo_user_id text,
    workspace_name text,
    workspace_id text,
    contact_id text,
    first_name text,
    last_name text,
    email text,
    linkedin_url text,
    current_title text,
    current_company text,
    email_count integer
);


--
-- Name: contacts_with_activity; Type: VIEW; Schema: pavan_preview; Owner: -
--

CREATE VIEW pavan_preview.contacts_with_activity AS
 SELECT mongo_user_id,
    workspace_id,
    workspace_name,
    contact_id,
    first_name,
    last_name,
    email,
    linkedin_url,
    current_title,
    current_company,
    email_count
   FROM public.pavan_preview_data;


--
-- Name: email_contact_match; Type: TABLE; Schema: stg; Owner: -
--

CREATE TABLE stg.email_contact_match (
    contact_id text,
    message_id text,
    subject text,
    ts timestamp with time zone,
    sender text,
    direction text
);


--
-- Name: email_timeline; Type: VIEW; Schema: pavan_preview; Owner: -
--

CREATE VIEW pavan_preview.email_timeline AS
 SELECT contact_id,
    message_id,
    'email'::text AS channel,
    ts,
    subject AS detail,
    sender,
    direction
   FROM stg.email_contact_match;


--
-- Name: user_contacts; Type: VIEW; Schema: pavan_preview; Owner: -
--

CREATE VIEW pavan_preview.user_contacts AS
 SELECT DISTINCT ((doc -> 'user_id'::text) ->> '$oid'::text) AS mongo_user_id,
    ((doc -> 'contact_id'::text) ->> '$oid'::text) AS contact_id,
    ((doc -> 'list_id'::text) ->> '$oid'::text) AS list_id,
    ((doc -> 'workspace_id'::text) ->> '$oid'::text) AS workspace_id,
    (doc ->> 'customer'::text) AS customer_label
   FROM stg.contact_custom_attrs
  WHERE ((((doc -> 'contact_id'::text) ->> '$oid'::text) ~ '^[0-9a-f]{24}$'::text) AND (COALESCE(((doc ->> 'contact_deleted'::text))::boolean, false) = false));


--
-- Name: user_linkedin_connections; Type: TABLE; Schema: stg; Owner: -
--

CREATE TABLE stg.user_linkedin_connections (
    doc jsonb
);


--
-- Name: linkedin_status; Type: VIEW; Schema: pavan_preview; Owner: -
--

CREATE VIEW pavan_preview.linkedin_status AS
 SELECT uc.mongo_user_id,
    uc.contact_id,
        CASE
            WHEN (conn.vanity IS NOT NULL) THEN 'connected'::text
            ELSE 'not_connected'::text
        END AS status,
    conn.connected_on
   FROM ((pavan_preview.user_contacts uc
     JOIN pavan_preview.contacts c ON ((c.contact_id = uc.contact_id)))
     LEFT JOIN ( SELECT DISTINCT ((user_linkedin_connections.doc -> 'user_id'::text) ->> '$oid'::text) AS mongo_user_id,
            lower((user_linkedin_connections.doc ->> 'vanity_name'::text)) AS vanity,
            (((user_linkedin_connections.doc -> 'connected_on'::text) ->> '$date'::text))::timestamp with time zone AS connected_on
           FROM stg.user_linkedin_connections
          WHERE ((user_linkedin_connections.doc ->> 'vanity_name'::text) IS NOT NULL)) conn ON (((conn.mongo_user_id = uc.mongo_user_id) AND (conn.vanity = lower(regexp_replace(regexp_replace(COALESCE(c.linkedin_url, ''::text), '^.*/in/'::text, ''::text), '/.*$'::text, ''::text))) AND (COALESCE(c.linkedin_url, ''::text) <> ''::text))));


--
-- Name: linkedin_messages; Type: TABLE; Schema: stg; Owner: -
--

CREATE TABLE stg.linkedin_messages (
    doc jsonb
);


--
-- Name: linkedin_timeline; Type: VIEW; Schema: pavan_preview; Owner: -
--

CREATE VIEW pavan_preview.linkedin_timeline AS
 WITH msg AS (
         SELECT (m.doc ->> 'user_id'::text) AS mongo_user_id_oid,
            ((m.doc -> 'user_id'::text) ->> '$oid'::text) AS mongo_user_id,
            (m.doc ->> 'sent_at'::text) AS sent_raw,
            (((m.doc -> 'sent_at'::text) ->> '$date'::text))::timestamp with time zone AS ts,
            (m.doc ->> 'sender_name'::text) AS sender_name,
            (m.doc ->> 'receiver_names'::text) AS receiver_names,
            "left"((m.doc ->> 'message_text'::text), 300) AS message_text
           FROM stg.linkedin_messages m
        )
 SELECT DISTINCT c.contact_id,
    'linkedin'::text AS channel,
    msg.ts,
    msg.message_text AS detail,
    msg.sender_name AS sender,
        CASE
            WHEN (lower(msg.sender_name) = 'pavan kanugo'::text) THEN 'outbound'::text
            ELSE 'inbound'::text
        END AS direction
   FROM (msg
     JOIN pavan_preview.contacts c ON ((lower(TRIM(BOTH FROM ((c.first_name || ' '::text) || c.last_name))) = lower(TRIM(BOTH FROM
        CASE
            WHEN (lower(msg.sender_name) = 'pavan kanugo'::text) THEN msg.receiver_names
            ELSE msg.sender_name
        END)))))
  WHERE ((msg.ts IS NOT NULL) AND (c.first_name IS NOT NULL) AND (c.last_name IS NOT NULL) AND (c.last_name <> '-'::text));


--
-- Name: map_user; Type: TABLE; Schema: stg; Owner: -
--

CREATE TABLE stg.map_user (
    mongo_id text NOT NULL,
    pg_user_id integer NOT NULL,
    email text,
    org_id integer,
    mongo_tenant_id text
);


--
-- Name: user_map; Type: VIEW; Schema: pavan_preview; Owner: -
--

CREATE VIEW pavan_preview.user_map AS
 SELECT pg_user_id,
    mongo_id AS mongo_user_id,
    email,
    org_id,
    mongo_tenant_id
   FROM stg.map_user;


--
-- Name: account_hierarchy; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.account_hierarchy (
    id integer NOT NULL,
    org_id integer NOT NULL,
    parent_account_id integer NOT NULL,
    child_account_id integer NOT NULL,
    relationship_type text DEFAULT 'subsidiary'::text NOT NULL,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT account_hierarchy_relationship_type_check CHECK ((relationship_type = ANY (ARRAY['subsidiary'::text, 'division'::text, 'partner'::text, 'acquired'::text])))
);


--
-- Name: account_hierarchy_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.account_hierarchy_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: account_hierarchy_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.account_hierarchy_id_seq OWNED BY public.account_hierarchy.id;


--
-- Name: account_relationships; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.account_relationships (
    id integer NOT NULL,
    org_id integer NOT NULL,
    account_id integer NOT NULL,
    relationship text NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    approved_by integer,
    approved_at timestamp with time zone,
    ended_at timestamp with time zone,
    notes text,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT account_relationships_approval_shape_chk CHECK ((((status = 'active'::text) AND (approved_by IS NOT NULL) AND (approved_at IS NOT NULL)) OR ((status <> 'active'::text) AND ((approved_at IS NULL) OR (approved_by IS NOT NULL))))),
    CONSTRAINT account_relationships_kind_chk CHECK ((relationship = ANY (ARRAY['vendor'::text, 'partner'::text, 'reseller'::text]))),
    CONSTRAINT account_relationships_status_chk CHECK ((status = ANY (ARRAY['pending'::text, 'active'::text, 'rejected'::text, 'ended'::text])))
);


--
-- Name: TABLE account_relationships; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.account_relationships IS 'What an org is to us — vendor, partner, reseller — separate from and additive to accounts.account_type, which is sales lifecycle. Multi-valued: an account can be a customer AND a partner AND a vendor. Approved once per relationship by a named approver, not per project.';


--
-- Name: account_relationships_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.account_relationships_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: account_relationships_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.account_relationships_id_seq OWNED BY public.account_relationships.id;


--
-- Name: account_team_members; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.account_team_members (
    id integer NOT NULL,
    org_id integer NOT NULL,
    account_team_id integer NOT NULL,
    contact_id integer,
    role character varying(50) DEFAULT 'member'::character varying NOT NULL,
    is_primary boolean DEFAULT false NOT NULL,
    notes text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT account_team_members_role_check CHECK (((role)::text = ANY ((ARRAY['lead'::character varying, 'member'::character varying, 'sponsor'::character varying, 'approver'::character varying, 'other'::character varying])::text[])))
);


--
-- Name: TABLE account_team_members; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.account_team_members IS 'Contacts belonging to a customer-side account team. contact_id is nullable to allow placeholder members before a contact record exists.';


--
-- Name: account_team_members_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.account_team_members_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: account_team_members_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.account_team_members_id_seq OWNED BY public.account_team_members.id;


--
-- Name: account_teams; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.account_teams (
    id integer NOT NULL,
    org_id integer NOT NULL,
    account_id integer NOT NULL,
    name character varying(150) NOT NULL,
    dimension character varying(50) DEFAULT 'custom'::character varying NOT NULL,
    parent_team_id integer,
    description text,
    is_active boolean DEFAULT true NOT NULL,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE account_teams; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.account_teams IS 'Customer-side teams / buying groups / org units tied to an account. Dimension is a free key matching team_dimensions.key for grouping.';


--
-- Name: COLUMN account_teams.dimension; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.account_teams.dimension IS 'Soft reference to team_dimensions.key. Examples: executive, buying_group, project, geography, custom. Stored as plain text so dimension vocab can evolve without cascading FK updates.';


--
-- Name: account_teams_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.account_teams_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: account_teams_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.account_teams_id_seq OWNED BY public.account_teams.id;


--
-- Name: accounts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.accounts (
    id integer NOT NULL,
    name character varying(255) NOT NULL,
    domain character varying(255),
    industry character varying(100),
    size character varying(50),
    location character varying(255),
    description text,
    owner_id integer,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    deleted_at timestamp without time zone,
    org_id integer NOT NULL,
    sla_tier_id integer,
    sla_tier_override boolean DEFAULT false NOT NULL,
    research_notes text,
    research_updated_at timestamp without time zone,
    research_meta jsonb DEFAULT '{}'::jsonb,
    account_disposition character varying(50),
    account_revisit_date date,
    client_id integer,
    external_refs jsonb DEFAULT '{}'::jsonb NOT NULL,
    needs_domain_review boolean DEFAULT false NOT NULL,
    linkedin_company_url character varying(500),
    account_type character varying(20) DEFAULT 'none'::character varying NOT NULL,
    linkedin_company_id text,
    CONSTRAINT chk_account_disposition CHECK (((account_disposition IS NULL) OR ((account_disposition)::text = ANY ((ARRAY['kill_account'::character varying, 'long_term_account'::character varying, 'unable_to_decide_account'::character varying])::text[])))),
    CONSTRAINT chk_account_type CHECK (((account_type)::text = ANY ((ARRAY['none'::character varying, 'target'::character varying, 'customer'::character varying, 'churned'::character varying])::text[])))
);


--
-- Name: COLUMN accounts.research_notes; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.accounts.research_notes IS 'AI-generated account research (Stage 1). Cached and reused across all prospects at this account.';


--
-- Name: COLUMN accounts.research_updated_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.accounts.research_updated_at IS 'When research_notes was last regenerated. Used to determine cache staleness (default: 30 days).';


--
-- Name: COLUMN accounts.research_meta; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.accounts.research_meta IS 'Metadata about the AI generation: provider, model, prompt_id, prompt_source, generated_by_user_id, generated_at.';


--
-- Name: COLUMN accounts.account_type; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.accounts.account_type IS 'Authoritative account classification (D12): none|target|customer|churned. customer→churn play, target→inbound play. Backfilled from won-deal/client_id, RevOps-overridable.';


--
-- Name: COLUMN accounts.linkedin_company_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.accounts.linkedin_company_id IS 'Stable LinkedIn numeric company id (e.g. 9261371) — the same integer across urn:li:company / fs_salesCompany / fsd_company and /company/<id>. Captured by the Chrome extension. Preferred over linkedin_company_url for capture-time account dedup (slug-change resilient, and the only structured key Sales Navigator exposes for a company). Nullable, non-unique by design; set only when empty, never overwritten.';


--
-- Name: accounts_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.accounts_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: accounts_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.accounts_id_seq OWNED BY public.accounts.id;


--
-- Name: action_config; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.action_config (
    id integer NOT NULL,
    user_id integer NOT NULL,
    generation_mode text DEFAULT '["playbook","rules","ai"]'::text,
    ai_enhanced_generation boolean DEFAULT true,
    generate_on_stage_change boolean DEFAULT true,
    generate_on_meeting_scheduled boolean DEFAULT false,
    generate_on_email_next_steps boolean DEFAULT false,
    detection_mode character varying(50) DEFAULT 'hybrid'::character varying,
    confidence_threshold integer DEFAULT 70,
    auto_complete_threshold integer DEFAULT 95,
    enable_learning boolean DEFAULT true,
    detect_from_emails boolean DEFAULT true,
    detect_from_meetings boolean DEFAULT true,
    detect_from_documents boolean DEFAULT false,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    org_id integer NOT NULL,
    agentic_proposals_enabled boolean DEFAULT true,
    agentic_auto_approve_low_risk boolean DEFAULT false,
    agentic_notification_channel character varying(50) DEFAULT 'in_app'::character varying,
    ai_settings jsonb DEFAULT '{}'::jsonb NOT NULL,
    last_generated_at timestamp with time zone,
    CONSTRAINT action_config_auto_complete_threshold_check CHECK (((auto_complete_threshold >= 0) AND (auto_complete_threshold <= 100))),
    CONSTRAINT action_config_confidence_threshold_check CHECK (((confidence_threshold >= 0) AND (confidence_threshold <= 100))),
    CONSTRAINT action_config_detection_mode_check CHECK (((detection_mode)::text = ANY ((ARRAY['hybrid'::character varying, 'ai_only'::character varying, 'rules_only'::character varying, 'manual'::character varying])::text[])))
);


--
-- Name: TABLE action_config; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.action_config IS 'User configuration for action generation and completion detection';


--
-- Name: action_config_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.action_config_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: action_config_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.action_config_id_seq OWNED BY public.action_config.id;


--
-- Name: action_suggestions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.action_suggestions (
    id integer NOT NULL,
    action_id integer NOT NULL,
    user_id integer NOT NULL,
    evidence_type character varying(50) NOT NULL,
    evidence_id integer NOT NULL,
    evidence_snippet text,
    confidence integer NOT NULL,
    reasoning text,
    detection_source character varying(50) DEFAULT 'hybrid'::character varying,
    status character varying(50) DEFAULT 'pending'::character varying,
    suggested_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    resolved_at timestamp without time zone,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    org_id integer NOT NULL,
    CONSTRAINT action_suggestions_confidence_check CHECK (((confidence >= 0) AND (confidence <= 100))),
    CONSTRAINT action_suggestions_detection_source_check CHECK (((detection_source)::text = ANY ((ARRAY['rules'::character varying, 'ai'::character varying, 'hybrid'::character varying])::text[]))),
    CONSTRAINT action_suggestions_evidence_type_check CHECK (((evidence_type)::text = ANY ((ARRAY['email'::character varying, 'meeting'::character varying, 'document'::character varying])::text[]))),
    CONSTRAINT action_suggestions_status_check CHECK (((status)::text = ANY ((ARRAY['pending'::character varying, 'accepted'::character varying, 'dismissed'::character varying, 'snoozed'::character varying])::text[])))
);


--
-- Name: TABLE action_suggestions; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.action_suggestions IS 'AI/rule-based suggestions for completing actions based on emails/meetings';


--
-- Name: action_suggestions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.action_suggestions_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: action_suggestions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.action_suggestions_id_seq OWNED BY public.action_suggestions.id;


--
-- Name: actions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.actions (
    id integer NOT NULL,
    user_id integer,
    deal_id integer,
    contact_id integer,
    type character varying(50),
    priority character varying(20) DEFAULT 'medium'::character varying,
    title character varying(255) NOT NULL,
    description text,
    context text,
    due_date timestamp without time zone,
    completed boolean DEFAULT false,
    completed_at timestamp without time zone,
    source character varying(50) DEFAULT 'manual'::character varying,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    source_id character varying(255),
    metadata jsonb,
    action_type character varying(50),
    suggested_action text,
    account_id integer,
    keywords text[],
    deal_stage character varying(50),
    auto_completed boolean DEFAULT false,
    completion_confidence integer,
    completion_evidence jsonb,
    requires_external_evidence boolean DEFAULT false,
    health_param character varying(10) DEFAULT NULL::character varying,
    source_rule character varying(80) DEFAULT NULL::character varying,
    status character varying DEFAULT 'not_started'::character varying,
    is_internal boolean DEFAULT false,
    completed_by integer,
    next_step character varying,
    org_id integer NOT NULL,
    snoozed_until timestamp without time zone,
    snooze_reason text,
    snooze_duration character varying(50) DEFAULT NULL::character varying,
    strap_id integer,
    escalation_sent_at timestamp with time zone,
    notification_sent_at timestamp with time zone,
    contract_id integer,
    playbook_play_id integer,
    case_id integer,
    playbook_id integer,
    playbook_name character varying(255),
    source_module character varying(50),
    external_refs jsonb DEFAULT '{}'::jsonb NOT NULL,
    intended_role_id integer,
    assignment_source text,
    handover_id integer,
    CONSTRAINT actions_assignment_source_check CHECK (((assignment_source IS NULL) OR (assignment_source = ANY (ARRAY['role_holder'::text, 'team_queue'::text, 'project_owner'::text, 'manual_override'::text, 'reassigned'::text])))),
    CONSTRAINT actions_next_step_check CHECK (((next_step)::text = ANY ((ARRAY['email'::character varying, 'call'::character varying, 'whatsapp'::character varying, 'linkedin'::character varying, 'slack'::character varying, 'document'::character varying, 'internal_task'::character varying])::text[]))),
    CONSTRAINT actions_status_check CHECK (((status)::text = ANY ((ARRAY['not_started'::character varying, 'in_progress'::character varying, 'blocked'::character varying, 'snoozed'::character varying, 'completed'::character varying, 'skipped'::character varying, 'cancelled'::character varying])::text[]))),
    CONSTRAINT chk_actions_source_module CHECK (((source_module IS NULL) OR ((source_module)::text = ANY ((ARRAY['deals'::character varying, 'prospecting'::character varying, 'contracts'::character varying, 'handovers'::character varying, 'service'::character varying, 'agency'::character varying, 'general'::character varying])::text[]))))
);


--
-- Name: COLUMN actions.source; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.actions.source IS 'Source of the action (e.g., outlook_email, manual, calendar)';


--
-- Name: COLUMN actions.source_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.actions.source_id IS 'ID from the source system (e.g., Outlook message ID)';


--
-- Name: COLUMN actions.action_type; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.actions.action_type IS 'Type of action: email_send, meeting_schedule, document_prep, task_complete, manual';


--
-- Name: COLUMN actions.keywords; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.actions.keywords IS 'Keywords used for matching completion evidence';


--
-- Name: COLUMN actions.completion_evidence; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.actions.completion_evidence IS 'JSON evidence of what triggered completion: {type: email/meeting, id: 123, snippet: "..."}';


--
-- Name: COLUMN actions.contract_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.actions.contract_id IS 'FK to contracts. Set when this action was generated for or manually linked to a contract.';


--
-- Name: COLUMN actions.intended_role_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.actions.intended_role_id IS 'org_roles.id that should own this action per its play''s owner role. Retained even when unresolvable, so an unfilled role is queryable. NULL = not play-derived.';


--
-- Name: COLUMN actions.assignment_source; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.actions.assignment_source IS 'Which PlayRouteResolver tier produced user_id. project_owner means no holder of intended_role_id was found — surface this in the UI. As of 2026_73.';


--
-- Name: actions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.actions_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: actions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.actions_id_seq OWNED BY public.actions.id;


--
-- Name: activity_inflow_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.activity_inflow_events (
    id integer NOT NULL,
    org_id integer NOT NULL,
    provider text NOT NULL,
    dedupe_key text NOT NULL,
    event_type text DEFAULT 'form_submission'::text NOT NULL,
    form_name text,
    occurred_at timestamp with time zone NOT NULL,
    external_id text,
    contact_snapshot jsonb DEFAULT '{}'::jsonb NOT NULL,
    status text DEFAULT 'pending_review'::text NOT NULL,
    resolution jsonb DEFAULT '{}'::jsonb NOT NULL,
    error_detail text,
    reviewed_by integer,
    reviewed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_aie_event_type CHECK ((event_type = 'form_submission'::text)),
    CONSTRAINT chk_aie_status CHECK ((status = ANY (ARRAY['pending_review'::text, 'processed'::text, 'skipped'::text, 'error'::text])))
);


--
-- Name: TABLE activity_inflow_events; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.activity_inflow_events IS 'P8 Motion-2 inbound activity log (HubSpot form submissions). Every inbound event is recorded here regardless of form_inflow.mode; auto mode executes immediately, review mode parks as pending_review. dedupe_key = provider-scoped idempotency (portal:contact:minute for HubSpot).';


--
-- Name: activity_inflow_events_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.activity_inflow_events_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: activity_inflow_events_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.activity_inflow_events_id_seq OWNED BY public.activity_inflow_events.id;


--
-- Name: agent_proposals; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.agent_proposals (
    id integer NOT NULL,
    org_id integer NOT NULL,
    user_id integer NOT NULL,
    deal_id integer,
    contact_id integer,
    account_id integer,
    action_id integer,
    proposal_type character varying(50) NOT NULL,
    status character varying(30) DEFAULT 'pending'::character varying NOT NULL,
    payload jsonb NOT NULL,
    original_payload jsonb,
    reasoning text,
    confidence numeric(3,2),
    source character varying(50) NOT NULL,
    source_context jsonb,
    execution_result jsonb,
    reviewed_by integer,
    reviewed_at timestamp without time zone,
    rejection_reason text,
    executed_at timestamp without time zone,
    error_message text,
    retry_count integer DEFAULT 0 NOT NULL,
    expires_at timestamp without time zone,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL
);


--
-- Name: agent_proposals_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.agent_proposals_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: agent_proposals_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.agent_proposals_id_seq OWNED BY public.agent_proposals.id;


--
-- Name: ai_budget_alerts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ai_budget_alerts (
    org_id integer NOT NULL,
    user_id integer NOT NULL,
    day date NOT NULL,
    limit_usd numeric(10,2),
    spent_usd numeric(10,4),
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: org_credentials; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.org_credentials (
    id bigint NOT NULL,
    org_id integer NOT NULL,
    user_id integer,
    provider text NOT NULL,
    label text,
    endpoint_url text,
    key_ciphertext bytea NOT NULL,
    key_iv bytea NOT NULL,
    key_tag bytea NOT NULL,
    key_last4 text NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    last_used_at timestamp with time zone,
    last_validated_at timestamp with time zone,
    last_validation_error text,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    purpose character varying(20) DEFAULT 'ai'::character varying NOT NULL,
    CONSTRAINT ai_credentials_status_chk CHECK ((status = ANY (ARRAY['active'::text, 'revoked'::text, 'invalid'::text]))),
    CONSTRAINT org_credentials_purpose_check CHECK (((purpose)::text = ANY ((ARRAY['ai'::character varying, 'enrichment'::character varying, 'email'::character varying, 'esign'::character varying, 'storage'::character varying])::text[])))
);


--
-- Name: ai_credentials_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.ai_credentials_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ai_credentials_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.ai_credentials_id_seq OWNED BY public.org_credentials.id;


--
-- Name: ai_kill_switch_log; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ai_kill_switch_log (
    id integer NOT NULL,
    org_id integer NOT NULL,
    enabled boolean NOT NULL,
    reason text,
    changed_by integer,
    changed_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: ai_kill_switch_log_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.ai_kill_switch_log_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ai_kill_switch_log_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.ai_kill_switch_log_id_seq OWNED BY public.ai_kill_switch_log.id;


--
-- Name: ai_processing_log; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ai_processing_log (
    id integer NOT NULL,
    user_id integer NOT NULL,
    source character varying(50) NOT NULL,
    source_id character varying(255) NOT NULL,
    prompt_tokens integer,
    completion_tokens integer,
    total_tokens integer,
    confidence_score numeric(3,2),
    actions_generated integer,
    success boolean DEFAULT true,
    error_message text,
    processing_time_ms integer,
    created_at timestamp without time zone DEFAULT now(),
    org_id integer NOT NULL
);


--
-- Name: ai_processing_log_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.ai_processing_log_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ai_processing_log_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.ai_processing_log_id_seq OWNED BY public.ai_processing_log.id;


--
-- Name: ai_token_usage; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ai_token_usage (
    id integer NOT NULL,
    org_id integer NOT NULL,
    user_id integer NOT NULL,
    call_type character varying(50) NOT NULL,
    model character varying(100),
    prompt_tokens integer DEFAULT 0 NOT NULL,
    completion_tokens integer DEFAULT 0 NOT NULL,
    total_tokens integer DEFAULT 0 NOT NULL,
    deal_id integer,
    action_id integer,
    proposal_id integer,
    email_id integer,
    estimated_cost_usd numeric(10,6),
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    key_source text,
    provider text,
    cache_read_tokens integer DEFAULT 0 NOT NULL,
    cache_creation_tokens integer DEFAULT 0 NOT NULL
);


--
-- Name: ai_token_usage_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.ai_token_usage_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ai_token_usage_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.ai_token_usage_id_seq OWNED BY public.ai_token_usage.id;


--
-- Name: ai_user_budgets; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ai_user_budgets (
    org_id integer NOT NULL,
    user_id integer NOT NULL,
    daily_limit_usd numeric(10,2) NOT NULL,
    updated_by integer,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT ai_user_budgets_daily_limit_usd_check CHECK ((daily_limit_usd >= (0)::numeric))
);


--
-- Name: baseline_reports; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.baseline_reports (
    id integer NOT NULL,
    org_id integer NOT NULL,
    client_id integer,
    snapshot_id integer NOT NULL,
    connection_id integer NOT NULL,
    branding character varying(50) DEFAULT 'gowarm'::character varying NOT NULL,
    label_name character varying(255),
    label_logo_url text,
    findings jsonb NOT NULL,
    narrative jsonb,
    narrative_model character varying(100),
    narrative_status character varying(50) DEFAULT 'none'::character varying NOT NULL,
    html text NOT NULL,
    share_token character varying(64),
    generated_by integer,
    generated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT baseline_reports_branding_check CHECK (((branding)::text = ANY ((ARRAY['gowarm'::character varying, 'white_label'::character varying])::text[]))),
    CONSTRAINT baseline_reports_narrative_status_check CHECK (((narrative_status)::text = ANY ((ARRAY['none'::character varying, 'ok'::character varying, 'unavailable'::character varying, 'failed'::character varying])::text[])))
);


--
-- Name: TABLE baseline_reports; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.baseline_reports IS 'Findings reports rendered from frozen baseline_snapshots. Derived + regenerable (no freeze trigger — the snapshot is the immutable artifact). findings = deterministic engine output; narrative = AI layer that never produces numbers. share_token grants unauthenticated HTML read. Introduced 2026_62.';


--
-- Name: baseline_reports_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.baseline_reports_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: baseline_reports_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.baseline_reports_id_seq OWNED BY public.baseline_reports.id;


--
-- Name: baseline_snapshots; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.baseline_snapshots (
    id integer NOT NULL,
    org_id integer NOT NULL,
    client_id integer,
    connection_id integer NOT NULL,
    crm_type character varying(50) NOT NULL,
    captured_at timestamp with time zone DEFAULT now() NOT NULL,
    history_from date,
    history_to date,
    metric_defs_version character varying(20) NOT NULL,
    baseline_config jsonb DEFAULT '{}'::jsonb NOT NULL,
    status character varying(50) DEFAULT 'pending'::character varying NOT NULL,
    metrics jsonb,
    segments jsonb,
    evidence jsonb,
    warnings jsonb,
    computed_by integer,
    error_detail text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT baseline_snapshots_crm_type_check CHECK (((crm_type)::text = ANY ((ARRAY['salesforce'::character varying, 'hubspot'::character varying])::text[]))),
    CONSTRAINT baseline_snapshots_frozen_payload_check CHECK ((((status)::text <> 'frozen'::text) OR ((metrics IS NOT NULL) AND (history_from IS NOT NULL)))),
    CONSTRAINT baseline_snapshots_status_check CHECK (((status)::text = ANY ((ARRAY['pending'::character varying, 'computing'::character varying, 'frozen'::character varying, 'failed'::character varying])::text[])))
);


--
-- Name: TABLE baseline_snapshots; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.baseline_snapshots IS 'Immutable pre-deployment metric snapshots (checklist Tier 1 #1). Rows with status=frozen reject UPDATE and DELETE at the trigger level. Written by BaselineCaptureService only. Introduced 2026_61.';


--
-- Name: baseline_snapshots_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.baseline_snapshots_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: baseline_snapshots_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.baseline_snapshots_id_seq OWNED BY public.baseline_snapshots.id;


--
-- Name: boq_items; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.boq_items (
    id integer NOT NULL,
    org_id integer NOT NULL,
    boq_id integer NOT NULL,
    section text,
    item_code text,
    description text NOT NULL,
    unit text,
    planned_qty numeric(16,3) DEFAULT 0 NOT NULL,
    rate numeric(16,2) DEFAULT 0 NOT NULL,
    planned_amount numeric(18,2) GENERATED ALWAYS AS (round((planned_qty * rate), 2)) STORED,
    sort_order integer DEFAULT 0 NOT NULL,
    notes text,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    vendor_account_id integer,
    procurement_ref text,
    procurement_status text DEFAULT 'not_required'::text NOT NULL,
    CONSTRAINT boq_items_procurement_status_chk CHECK ((procurement_status = ANY (ARRAY['not_required'::text, 'to_procure'::text, 'rfq_issued'::text, 'quoted'::text, 'po_issued'::text, 'in_transit'::text, 'delivered'::text]))),
    CONSTRAINT boq_items_qty_chk CHECK ((planned_qty >= (0)::numeric)),
    CONSTRAINT boq_items_rate_chk CHECK ((rate >= (0)::numeric))
);


--
-- Name: boq_progress; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.boq_progress (
    id integer NOT NULL,
    org_id integer NOT NULL,
    boq_item_id integer NOT NULL,
    entry_date date DEFAULT CURRENT_DATE NOT NULL,
    qty_delta numeric(16,3) DEFAULT 0 NOT NULL,
    rate_used numeric(16,2) NOT NULL,
    amount_delta numeric(18,2) GENERATED ALWAYS AS (round((qty_delta * rate_used), 2)) STORED,
    note text,
    reverses_id integer,
    recorded_by integer NOT NULL,
    recorded_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT boq_progress_reversal_shape_chk CHECK (((reverses_id IS NULL) OR (qty_delta <> (0)::numeric)))
);


--
-- Name: boq_variations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.boq_variations (
    id integer NOT NULL,
    org_id integer NOT NULL,
    boq_id integer NOT NULL,
    boq_item_id integer,
    reference text,
    description text NOT NULL,
    qty_delta numeric(16,3) DEFAULT 0 NOT NULL,
    rate numeric(16,2) DEFAULT 0 NOT NULL,
    amount_delta numeric(18,2) GENERATED ALWAYS AS (round((qty_delta * rate), 2)) STORED,
    status text DEFAULT 'proposed'::text NOT NULL,
    reason text,
    approved_by integer,
    approved_at timestamp with time zone,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT boq_variations_approval_shape_chk CHECK (((status <> 'approved'::text) OR ((approved_by IS NOT NULL) AND (approved_at IS NOT NULL)))),
    CONSTRAINT boq_variations_status_chk CHECK ((status = ANY (ARRAY['proposed'::text, 'approved'::text, 'rejected'::text])))
);


--
-- Name: boq_item_rollup; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.boq_item_rollup AS
 SELECT i.id AS boq_item_id,
    i.boq_id,
    i.org_id,
    i.section,
    i.item_code,
    i.description,
    i.unit,
    i.planned_qty,
    i.rate,
    i.planned_amount,
    COALESCE(v.qty_delta, (0)::numeric) AS approved_variation_qty,
    COALESCE(v.amount_delta, (0)::numeric) AS approved_variation_amount,
    (i.planned_amount + COALESCE(v.amount_delta, (0)::numeric)) AS sanctioned_amount,
    COALESCE(p.qty_done, (0)::numeric) AS executed_qty,
    COALESCE(p.amount_spent, (0)::numeric) AS spent_amount,
    ((i.planned_amount + COALESCE(v.amount_delta, (0)::numeric)) - COALESCE(p.amount_spent, (0)::numeric)) AS remaining_amount,
    COALESCE(p.entries, 0) AS entry_count,
    p.last_entry_date,
    i.vendor_account_id,
    va.name AS vendor_name,
    i.procurement_status,
    i.procurement_ref
   FROM (((public.boq_items i
     LEFT JOIN public.accounts va ON ((va.id = i.vendor_account_id)))
     LEFT JOIN LATERAL ( SELECT sum(pr.qty_delta) AS qty_done,
            sum(pr.amount_delta) AS amount_spent,
            (count(*))::integer AS entries,
            max(pr.entry_date) AS last_entry_date
           FROM public.boq_progress pr
          WHERE (pr.boq_item_id = i.id)) p ON (true))
     LEFT JOIN LATERAL ( SELECT sum(vr.qty_delta) AS qty_delta,
            sum(vr.amount_delta) AS amount_delta
           FROM public.boq_variations vr
          WHERE ((vr.boq_item_id = i.id) AND (vr.status = 'approved'::text))) v ON (true));


--
-- Name: VIEW boq_item_rollup; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON VIEW public.boq_item_rollup IS 'Per-BoQ-item aggregate: planned, approved variations, executed and remaining. Variations are added separately from planned_amount so overrun stays distinguishable from sanctioned scope growth.';


--
-- Name: boq_items_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.boq_items_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: boq_items_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.boq_items_id_seq OWNED BY public.boq_items.id;


--
-- Name: boq_progress_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.boq_progress_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: boq_progress_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.boq_progress_id_seq OWNED BY public.boq_progress.id;


--
-- Name: boq_section_rollup; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.boq_section_rollup AS
 SELECT r.boq_id,
    r.org_id,
    COALESCE(r.section, 'Unsectioned'::text) AS section,
    (count(*))::integer AS items,
    sum(r.planned_amount) AS planned_amount,
    sum(r.approved_variation_amount) AS approved_variation_amount,
    sum(r.sanctioned_amount) AS sanctioned_amount,
    sum(r.spent_amount) AS spent_amount,
    sum(r.remaining_amount) AS remaining_amount,
    (count(*) FILTER (WHERE (r.remaining_amount < (0)::numeric)))::integer AS overrun_items,
    (count(*) FILTER (WHERE (i.procurement_status = ANY (ARRAY['to_procure'::text, 'rfq_issued'::text, 'quoted'::text]))))::integer AS awaiting_order,
    (count(*) FILTER (WHERE (i.procurement_status = ANY (ARRAY['po_issued'::text, 'in_transit'::text]))))::integer AS on_order,
    (count(*) FILTER (WHERE (i.procurement_status = 'delivered'::text)))::integer AS delivered
   FROM (public.boq_item_rollup r
     JOIN public.boq_items i ON ((i.id = r.boq_item_id)))
  GROUP BY r.boq_id, r.org_id, COALESCE(r.section, 'Unsectioned'::text);


--
-- Name: VIEW boq_section_rollup; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON VIEW public.boq_section_rollup IS 'Per-section totals for a bill. overrun_items counts LINES over their own sanctioned amount, not the section net, so overspend is not masked by underspend on other lines.';


--
-- Name: boq_variations_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.boq_variations_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: boq_variations_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.boq_variations_id_seq OWNED BY public.boq_variations.id;


--
-- Name: boqs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.boqs (
    id integer NOT NULL,
    org_id integer NOT NULL,
    handover_id integer NOT NULL,
    name text DEFAULT 'Bill of Quantities'::text NOT NULL,
    status text DEFAULT 'draft'::text NOT NULL,
    currency text DEFAULT 'INR'::text NOT NULL,
    notes text,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT boqs_status_chk CHECK ((status = ANY (ARRAY['draft'::text, 'active'::text, 'archived'::text])))
);


--
-- Name: boqs_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.boqs_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: boqs_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.boqs_id_seq OWNED BY public.boqs.id;


--
-- Name: calendar_sync_history; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.calendar_sync_history (
    id integer NOT NULL,
    user_id integer NOT NULL,
    sync_type character varying(50) DEFAULT 'calendar'::character varying,
    status character varying(50) DEFAULT 'in_progress'::character varying,
    items_processed integer DEFAULT 0,
    items_failed integer DEFAULT 0,
    error_message text,
    last_sync_date timestamp without time zone,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    org_id integer NOT NULL
);


--
-- Name: calendar_sync_history_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.calendar_sync_history_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: calendar_sync_history_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.calendar_sync_history_id_seq OWNED BY public.calendar_sync_history.id;


--
-- Name: calls; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.calls (
    id integer NOT NULL,
    org_id integer NOT NULL,
    user_id integer NOT NULL,
    prospect_id integer,
    deal_id integer,
    account_id integer,
    contact_id integer,
    occurred_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    logged_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    direction character varying(16) DEFAULT 'outbound'::character varying NOT NULL,
    outcome character varying(32),
    duration_seconds integer,
    notes text,
    phone_used character varying(64),
    sequence_step_log_id integer,
    provider character varying(32),
    provider_call_id character varying(128),
    recording_url text,
    transcript_url text,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    callback_requested_at timestamp with time zone,
    status character varying(32) DEFAULT 'logged'::character varying NOT NULL,
    client_id integer,
    CONSTRAINT calls_direction_chk CHECK (((direction)::text = ANY ((ARRAY['outbound'::character varying, 'inbound'::character varying])::text[]))),
    CONSTRAINT calls_status_chk CHECK (((status)::text = ANY ((ARRAY['logged'::character varying, 'initiated'::character varying, 'ringing'::character varying, 'in_progress'::character varying, 'completed'::character varying, 'no_answer'::character varying, 'failed'::character varying, 'busy'::character varying, 'canceled'::character varying])::text[])))
);


--
-- Name: COLUMN calls.client_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.calls.client_id IS 'Agency Phase 7A (2026_55): the client this call was made on behalf of, DENORMALIZED and STAMPED AT CREATION from the prospect (prospects.client_id, org-checked) at the four call-creation sites. NULL = no prospect (unmatched inbound) or prospect has no client (every non-agency org / CRM call). Frozen like an invoice line: prospect_id is never reassigned post-insert, and later reassigning the prospect to another client does NOT retro-change this. FK ON DELETE SET NULL so deleting a client never deletes call history. See 2026_55_calls_client_id.sql.';


--
-- Name: calls_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.calls_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: calls_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.calls_id_seq OWNED BY public.calls.id;


--
-- Name: case_notes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.case_notes (
    id integer NOT NULL,
    org_id integer NOT NULL,
    case_id integer NOT NULL,
    author_id integer,
    body text NOT NULL,
    note_type character varying(30) DEFAULT 'comment'::character varying NOT NULL,
    is_internal boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT case_notes_note_type_check CHECK (((note_type)::text = ANY ((ARRAY['comment'::character varying, 'status_change'::character varying, 'assignment'::character varying, 'system'::character varying])::text[])))
);


--
-- Name: case_notes_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.case_notes_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: case_notes_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.case_notes_id_seq OWNED BY public.case_notes.id;


--
-- Name: case_plays; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.case_plays (
    id integer NOT NULL,
    org_id integer NOT NULL,
    case_id integer NOT NULL,
    play_id integer NOT NULL,
    status character varying(20) DEFAULT 'not_started'::character varying NOT NULL,
    assigned_to integer,
    assigned_role_id integer,
    due_at timestamp with time zone,
    completed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    title text,
    description text,
    channel text,
    priority text DEFAULT 'medium'::text,
    execution_type text DEFAULT 'parallel'::text NOT NULL,
    is_gate boolean DEFAULT false NOT NULL,
    due_date date,
    sort_order integer DEFAULT 0 NOT NULL,
    is_manual boolean DEFAULT false NOT NULL,
    action_id integer,
    stage_key text,
    CONSTRAINT case_plays_status_check CHECK (((status)::text = ANY ((ARRAY['not_started'::character varying, 'in_progress'::character varying, 'blocked'::character varying, 'snoozed'::character varying, 'completed'::character varying, 'skipped'::character varying, 'cancelled'::character varying])::text[])))
);


--
-- Name: case_plays_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.case_plays_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: case_plays_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.case_plays_id_seq OWNED BY public.case_plays.id;


--
-- Name: case_status_history; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.case_status_history (
    id integer NOT NULL,
    org_id integer NOT NULL,
    case_id integer NOT NULL,
    from_status character varying(50),
    to_status character varying(50) NOT NULL,
    changed_by integer,
    note text,
    changed_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: case_status_history_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.case_status_history_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: case_status_history_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.case_status_history_id_seq OWNED BY public.case_status_history.id;


--
-- Name: cases; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.cases (
    id integer NOT NULL,
    org_id integer NOT NULL,
    case_number character varying(30),
    subject character varying(500) NOT NULL,
    description text,
    status character varying(50) DEFAULT 'open'::character varying NOT NULL,
    priority character varying(20) DEFAULT 'medium'::character varying NOT NULL,
    account_id integer,
    contact_id integer,
    deal_id integer,
    sla_tier_id integer,
    assigned_team_id integer,
    assigned_to integer,
    created_by integer,
    playbook_id integer,
    response_due_at timestamp with time zone,
    resolution_due_at timestamp with time zone,
    first_responded_at timestamp with time zone,
    resolved_at timestamp with time zone,
    closed_at timestamp with time zone,
    response_breached boolean DEFAULT false NOT NULL,
    resolution_breached boolean DEFAULT false NOT NULL,
    tags text[],
    source character varying(50) DEFAULT 'manual'::character varying NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    client_id integer,
    CONSTRAINT cases_priority_check CHECK (((priority)::text = ANY ((ARRAY['low'::character varying, 'medium'::character varying, 'high'::character varying, 'critical'::character varying])::text[]))),
    CONSTRAINT cases_source_check CHECK (((source)::text = ANY ((ARRAY['manual'::character varying, 'email'::character varying, 'portal'::character varying])::text[]))),
    CONSTRAINT cases_status_check CHECK (((status)::text = ANY ((ARRAY['open'::character varying, 'in_progress'::character varying, 'pending_customer'::character varying, 'resolved'::character varying, 'closed'::character varying])::text[])))
);


--
-- Name: cases_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.cases_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: cases_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.cases_id_seq OWNED BY public.cases.id;


--
-- Name: client_activities; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.client_activities (
    id integer NOT NULL,
    client_id integer NOT NULL,
    org_id integer NOT NULL,
    user_id integer,
    activity_type character varying(100) NOT NULL,
    description text,
    metadata jsonb DEFAULT '{}'::jsonb,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: client_activities_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.client_activities_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: client_activities_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.client_activities_id_seq OWNED BY public.client_activities.id;


--
-- Name: client_portal_users; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.client_portal_users (
    id integer NOT NULL,
    client_id integer NOT NULL,
    org_id integer NOT NULL,
    email character varying(255) NOT NULL,
    first_name character varying(100),
    last_name character varying(100),
    role character varying(50) DEFAULT 'client_viewer'::character varying NOT NULL,
    invite_token character varying(64),
    magic_token character varying(64),
    magic_token_expires_at timestamp with time zone,
    invited_at timestamp with time zone,
    accepted_at timestamp with time zone,
    last_login_at timestamp with time zone,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: client_portal_users_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.client_portal_users_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: client_portal_users_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.client_portal_users_id_seq OWNED BY public.client_portal_users.id;


--
-- Name: client_team_members; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.client_team_members (
    id integer NOT NULL,
    client_id integer NOT NULL,
    user_id integer NOT NULL,
    role character varying(50) DEFAULT 'member'::character varying NOT NULL,
    assigned_at timestamp with time zone DEFAULT now() NOT NULL,
    assigned_by integer
);


--
-- Name: client_team_members_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.client_team_members_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: client_team_members_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.client_team_members_id_seq OWNED BY public.client_team_members.id;


--
-- Name: clients; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.clients (
    id integer NOT NULL,
    org_id integer NOT NULL,
    account_id integer,
    name character varying(255) NOT NULL,
    status character varying(50) DEFAULT 'active'::character varying NOT NULL,
    service_start_date date,
    service_notes text,
    logo_url text,
    report_token character varying(64),
    portal_enabled boolean DEFAULT false NOT NULL,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    archived_at timestamp with time zone,
    require_client_sender boolean DEFAULT false NOT NULL,
    escalation_overrides jsonb
);


--
-- Name: COLUMN clients.require_client_sender; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.clients.require_client_sender IS 'Agency Phase 3 (2026_53): when true, email steps for this client''s prospects may ONLY use a client-owned sender (prospecting_sender_accounts.client_id = clients.id). No active client sender → auto-send fails the step visibly (failAndPause) and manual draft-send is blocked, instead of falling back to the rep''s personal mailbox. Default false = legacy fallback behaviour.';


--
-- Name: COLUMN clients.escalation_overrides; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.clients.escalation_overrides IS 'Agency Phase 5 (2026_54): OPTIONAL partial escalation policy for this client. Overrides org_action_config.prospecting_escalation, which overrides ProspectingEscalationService.SYSTEM_DEFAULTS. Only the tier thresholds are overridable (tier1_hours/tier2_hours/tier3_hours); the merged tiers must stay strictly increasing. NULL or {} = no override (use org policy). Read by the escalation scan via COALESCE(escalation_overrides->>''tierN_hours'', org tierN) so client-less prospects are unaffected. See 2026_54_client_escalation_overrides.sql.';


--
-- Name: clients_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.clients_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: clients_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.clients_id_seq OWNED BY public.clients.id;


--
-- Name: communication_stewards; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.communication_stewards (
    id integer NOT NULL,
    org_id integer NOT NULL,
    user_id integer NOT NULL,
    granted_by integer,
    granted_at timestamp with time zone DEFAULT now() NOT NULL,
    revoked_by integer,
    revoked_at timestamp with time zone,
    note text
);


--
-- Name: TABLE communication_stewards; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.communication_stewards IS 'Explicit grant to triage unassigned captured messages org-wide. NOT inherited from project membership — being on Project A says nothing about whether someone should see the org-wide unassigned pool. Org admins and the user who connected the session hold it implicitly and are not listed here.';


--
-- Name: communication_stewards_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.communication_stewards_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: communication_stewards_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.communication_stewards_id_seq OWNED BY public.communication_stewards.id;


--
-- Name: competitors; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.competitors (
    id integer NOT NULL,
    user_id integer NOT NULL,
    name character varying(255) NOT NULL,
    aliases jsonb DEFAULT '[]'::jsonb,
    website character varying(500),
    notes text,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    org_id integer NOT NULL
);


--
-- Name: competitors_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.competitors_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: competitors_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.competitors_id_seq OWNED BY public.competitors.id;


--
-- Name: connection_job_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.connection_job_events (
    id bigint NOT NULL,
    org_id integer NOT NULL,
    owner_id integer NOT NULL,
    connection_id bigint NOT NULL,
    event_type text NOT NULL,
    from_company text,
    from_title text,
    to_company text,
    to_title text,
    detected_at timestamp with time zone DEFAULT now() NOT NULL,
    detection_source text DEFAULT 'csv_diff'::text NOT NULL,
    dedup_key text,
    confidence text DEFAULT 'medium'::text NOT NULL,
    is_into_target_account boolean,
    is_from_customer_account boolean,
    is_into_icp_role boolean,
    play_id integer,
    promoted_prospect_id integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    from_account_id integer,
    to_account_id integer,
    CONSTRAINT chk_connection_job_events_confidence CHECK ((confidence = ANY (ARRAY['low'::text, 'medium'::text, 'high'::text]))),
    CONSTRAINT chk_connection_job_events_source CHECK ((detection_source = ANY (ARRAY['csv_diff'::text, 'experience_diff'::text, 'catchup'::text]))),
    CONSTRAINT chk_connection_job_events_type CHECK ((event_type = ANY (ARRAY['role_change'::text, 'company_change'::text, 'disconnect_confirmed'::text, 'new_connection'::text])))
);


--
-- Name: TABLE connection_job_events; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.connection_job_events IS 'Detected job-change log. event_type fires immediately for changes; disconnect_confirmed only after the two-cycle gate (D9). Classification flags + play/prospect linkage are P1+.';


--
-- Name: COLUMN connection_job_events.detected_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.connection_job_events.detected_at IS 'When GoWarm detected the change (diff time), NOT when the person actually moved — the export only shows current role.';


--
-- Name: COLUMN connection_job_events.dedup_key; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.connection_job_events.dedup_key IS 'connection_id|to_company|normalized_to_title. One move = one event across detection sources (csv_diff/experience_diff/catchup).';


--
-- Name: COLUMN connection_job_events.from_account_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.connection_job_events.from_account_id IS 'Account the person LEFT, when the prior company resolves to a known account (set by P1+ classifier). Powers the churn play.';


--
-- Name: COLUMN connection_job_events.to_account_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.connection_job_events.to_account_id IS 'Account the person JOINED, when the new company resolves to a known account (set by P1+ classifier). Powers the target/pursue play.';


--
-- Name: connection_job_events_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.connection_job_events_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: connection_job_events_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.connection_job_events_id_seq OWNED BY public.connection_job_events.id;


--
-- Name: connection_snapshot_rows; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.connection_snapshot_rows (
    id bigint NOT NULL,
    org_id integer NOT NULL,
    snapshot_id bigint NOT NULL,
    connection_id bigint,
    raw_first_name text,
    raw_last_name text,
    raw_email text,
    raw_company text,
    raw_position text,
    raw_connected_on text,
    resolved boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE connection_snapshot_rows; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.connection_snapshot_rows IS 'Raw six-field export rows as parsed, retained for audit and re-diff. Resolved to a linkedin_connections row; unresolved rows are candidate new connections.';


--
-- Name: connection_snapshot_rows_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.connection_snapshot_rows_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: connection_snapshot_rows_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.connection_snapshot_rows_id_seq OWNED BY public.connection_snapshot_rows.id;


--
-- Name: connection_snapshots; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.connection_snapshots (
    id bigint NOT NULL,
    org_id integer NOT NULL,
    owner_id integer NOT NULL,
    seat_id bigint,
    source text NOT NULL,
    imported_at timestamp with time zone DEFAULT now() NOT NULL,
    row_count integer,
    parse_warnings jsonb DEFAULT '[]'::jsonb NOT NULL,
    is_complete boolean DEFAULT true NOT NULL,
    prior_snapshot_id bigint,
    CONSTRAINT chk_connection_snapshots_source CHECK ((source = ANY (ARRAY['csv_export'::text, 'extension_harvest'::text, 'on_demand'::text])))
);


--
-- Name: TABLE connection_snapshots; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.connection_snapshots IS 'One header per network import. is_complete=false suppresses disconnect firing (large-network export gaps, §E). prior_snapshot_id is what the diff ran against.';


--
-- Name: COLUMN connection_snapshots.is_complete; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.connection_snapshots.is_complete IS 'Set false when row_count drops anomalously below the running max for this seat. Disconnect events are suppressed on incomplete snapshots.';


--
-- Name: connection_snapshots_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.connection_snapshots_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: connection_snapshots_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.connection_snapshots_id_seq OWNED BY public.connection_snapshots.id;


--
-- Name: contact_activities; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.contact_activities (
    id integer NOT NULL,
    contact_id integer,
    user_id integer,
    activity_type character varying(50) NOT NULL,
    description text,
    metadata jsonb,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP
);


--
-- Name: contact_activities_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.contact_activities_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: contact_activities_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.contact_activities_id_seq OWNED BY public.contact_activities.id;


--
-- Name: contact_dotted_lines; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.contact_dotted_lines (
    id integer NOT NULL,
    org_id integer NOT NULL,
    contact_id integer NOT NULL,
    dotted_manager_id integer NOT NULL,
    notes text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: contact_dotted_lines_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.contact_dotted_lines_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: contact_dotted_lines_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.contact_dotted_lines_id_seq OWNED BY public.contact_dotted_lines.id;


--
-- Name: contact_identities; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.contact_identities (
    id integer NOT NULL,
    org_id integer NOT NULL,
    canonical_contact_id integer,
    canonical_prospect_id integer,
    identity_type character varying(50) NOT NULL,
    identity_value character varying(500) NOT NULL,
    confidence numeric(3,2) DEFAULT 1.0 NOT NULL,
    status character varying(30) DEFAULT 'confirmed'::character varying NOT NULL,
    confirmed_by integer,
    confirmed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT contact_identities_check CHECK (((canonical_contact_id IS NOT NULL) OR (canonical_prospect_id IS NOT NULL))),
    CONSTRAINT contact_identities_confidence_check CHECK (((confidence >= (0)::numeric) AND (confidence <= (1)::numeric))),
    CONSTRAINT contact_identities_status_check CHECK (((status)::text = ANY ((ARRAY['confirmed'::character varying, 'pending_review'::character varying, 'rejected'::character varying])::text[])))
);


--
-- Name: contact_identities_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.contact_identities_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: contact_identities_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.contact_identities_id_seq OWNED BY public.contact_identities.id;


--
-- Name: contact_roles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.contact_roles (
    id integer NOT NULL,
    org_id integer NOT NULL,
    side text NOT NULL,
    key text NOT NULL,
    name text NOT NULL,
    is_system boolean DEFAULT false NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    sort_order integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT contact_roles_side_chk CHECK ((side = ANY (ARRAY['customer'::text, 'vendor'::text, 'partner'::text])))
);


--
-- Name: TABLE contact_roles; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.contact_roles IS 'Configurable roles for EXTERNAL project people, per side. Sibling to org_roles, not an extension: org_roles is routable (plays resolve an assignee among users) and these are descriptive labels for people who are not users.';


--
-- Name: COLUMN contact_roles.is_system; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.contact_roles.is_system IS 'Referenced by application logic, so it may be renamed but not deleted. go_live_approver gates project sign-off; other is the fallback default for project_contacts.role.';


--
-- Name: contact_roles_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.contact_roles_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: contact_roles_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.contact_roles_id_seq OWNED BY public.contact_roles.id;


--
-- Name: contacts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.contacts (
    id integer NOT NULL,
    account_id integer,
    first_name character varying(100) NOT NULL,
    last_name character varying(100) NOT NULL,
    email character varying(255),
    phone character varying(50),
    title character varying(255),
    role_type character varying(50),
    location character varying(255),
    linkedin_url character varying(500),
    engagement_level character varying(20) DEFAULT 'medium'::character varying,
    last_contact_date timestamp without time zone,
    notes text,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    deleted_at timestamp without time zone,
    user_id integer,
    org_id integer NOT NULL,
    email_snoozed boolean DEFAULT false,
    email_snoozed_at timestamp with time zone,
    email_snoozed_by integer,
    email_snooze_reason text,
    converted_from_prospect_id integer,
    reports_to_contact_id integer,
    org_chart_title text,
    org_chart_seniority smallint DEFAULT 0,
    reports_to_confidence character varying(20) DEFAULT 'confirmed'::character varying NOT NULL,
    external_refs jsonb DEFAULT '{}'::jsonb NOT NULL,
    CONSTRAINT contacts_reports_to_confidence_check CHECK (((reports_to_confidence)::text = ANY ((ARRAY['confirmed'::character varying, 'best_guess'::character varying])::text[]))),
    CONSTRAINT contacts_role_type_check CHECK (((role_type)::text = ANY ((ARRAY['decision_maker'::character varying, 'champion'::character varying, 'influencer'::character varying, 'user'::character varying, 'economic_buyer'::character varying, 'executive'::character varying, 'legal'::character varying, 'procurement'::character varying, 'security'::character varying, 'it'::character varying])::text[])))
);


--
-- Name: contacts_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.contacts_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: contacts_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.contacts_id_seq OWNED BY public.contacts.id;


--
-- Name: contract_approval_config; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.contract_approval_config (
    id integer NOT NULL,
    org_id integer NOT NULL,
    contract_type character varying(50) DEFAULT '*'::character varying NOT NULL,
    value_threshold numeric(15,2),
    approver_role character varying(50) NOT NULL,
    approver_user_id integer,
    step_order integer DEFAULT 1 NOT NULL,
    is_required boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: contract_approval_config_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.contract_approval_config_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: contract_approval_config_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.contract_approval_config_id_seq OWNED BY public.contract_approval_config.id;


--
-- Name: contract_approvals; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.contract_approvals (
    id integer NOT NULL,
    contract_id integer NOT NULL,
    org_id integer NOT NULL,
    step_order integer DEFAULT 1 NOT NULL,
    approver_user_id integer,
    approver_role character varying(50),
    status character varying(20) DEFAULT 'pending'::character varying NOT NULL,
    decision_note text,
    decided_at timestamp with time zone,
    is_required boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: contract_approvals_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.contract_approvals_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: contract_approvals_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.contract_approvals_id_seq OWNED BY public.contract_approvals.id;


--
-- Name: contract_document_versions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.contract_document_versions (
    id integer NOT NULL,
    contract_id integer NOT NULL,
    org_id integer NOT NULL,
    document_url text NOT NULL,
    document_provider character varying(30),
    version_label character varying(20),
    version_type character varying(10),
    round_number integer DEFAULT 1 NOT NULL,
    comment text,
    uploaded_by integer NOT NULL,
    is_current boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    version_major integer DEFAULT 1,
    version_minor integer DEFAULT 0,
    is_superseded boolean DEFAULT false,
    upload_comment text,
    is_executed boolean DEFAULT false
);


--
-- Name: COLUMN contract_document_versions.version_major; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.contract_document_versions.version_major IS 'Major version (1.0, 2.0): new customer-facing draft or significant revision';


--
-- Name: COLUMN contract_document_versions.version_minor; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.contract_document_versions.version_minor IS 'Minor version (1.1, 1.2): internal iteration within the same major version';


--
-- Name: contract_document_versions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.contract_document_versions_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: contract_document_versions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.contract_document_versions_id_seq OWNED BY public.contract_document_versions.id;


--
-- Name: contract_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.contract_events (
    id integer NOT NULL,
    contract_id integer NOT NULL,
    org_id integer NOT NULL,
    event_type character varying(60) NOT NULL,
    actor_id integer,
    payload jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: contract_events_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.contract_events_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: contract_events_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.contract_events_id_seq OWNED BY public.contract_events.id;


--
-- Name: contract_play_instances; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.contract_play_instances (
    id integer NOT NULL,
    org_id integer NOT NULL,
    contract_id integer NOT NULL,
    play_id integer,
    stage_key text NOT NULL,
    title text NOT NULL,
    description text,
    channel text,
    priority text DEFAULT 'medium'::text,
    execution_type text DEFAULT 'parallel'::text NOT NULL,
    is_gate boolean DEFAULT false NOT NULL,
    due_date date,
    sort_order integer DEFAULT 0 NOT NULL,
    status text DEFAULT 'not_started'::text NOT NULL,
    is_manual boolean DEFAULT false NOT NULL,
    action_id integer,
    completed_at timestamp with time zone,
    completed_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT contract_play_instances_status_check CHECK ((status = ANY (ARRAY['not_started'::text, 'in_progress'::text, 'blocked'::text, 'snoozed'::text, 'completed'::text, 'skipped'::text, 'cancelled'::text])))
);


--
-- Name: contract_play_instances_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.contract_play_instances_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: contract_play_instances_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.contract_play_instances_id_seq OWNED BY public.contract_play_instances.id;


--
-- Name: contract_plays; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.contract_plays (
    id integer NOT NULL,
    org_id integer NOT NULL,
    contract_id integer NOT NULL,
    playbook_id integer NOT NULL,
    play_id integer NOT NULL,
    stage_key character varying(100) NOT NULL,
    status character varying(20) DEFAULT 'pending'::character varying NOT NULL,
    assigned_to integer,
    due_at timestamp with time zone,
    completed_at timestamp with time zone,
    completed_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT contract_plays_status_check CHECK (((status)::text = ANY ((ARRAY['pending'::character varying, 'in_progress'::character varying, 'completed'::character varying, 'skipped'::character varying])::text[])))
);


--
-- Name: contract_plays_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.contract_plays_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: contract_plays_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.contract_plays_id_seq OWNED BY public.contract_plays.id;


--
-- Name: contract_signatories; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.contract_signatories (
    id integer NOT NULL,
    contract_id integer NOT NULL,
    org_id integer NOT NULL,
    name character varying(255) NOT NULL,
    email character varying(255) NOT NULL,
    signatory_type character varying(20) DEFAULT 'external'::character varying NOT NULL,
    role character varying(50) DEFAULT 'signer'::character varying NOT NULL,
    signed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    cc_recipients jsonb DEFAULT '[]'::jsonb
);


--
-- Name: COLUMN contract_signatories.cc_recipients; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.contract_signatories.cc_recipients IS 'Array of {name, email} objects — CC recipients on the e-signature request';


--
-- Name: contract_signatories_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.contract_signatories_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: contract_signatories_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.contract_signatories_id_seq OWNED BY public.contract_signatories.id;


--
-- Name: contract_templates; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.contract_templates (
    id integer NOT NULL,
    org_id integer NOT NULL,
    contract_type text NOT NULL,
    name text NOT NULL,
    description text,
    file_url text NOT NULL,
    file_name text NOT NULL,
    file_size integer,
    is_active boolean DEFAULT true,
    uploaded_by integer,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now()
);


--
-- Name: TABLE contract_templates; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.contract_templates IS 'Master contract templates per org. Managed via Org Admin → CLM → Templates.';


--
-- Name: contract_templates_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.contract_templates_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: contract_templates_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.contract_templates_id_seq OWNED BY public.contract_templates.id;


--
-- Name: contract_workflow_config; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.contract_workflow_config (
    id integer NOT NULL,
    org_id integer NOT NULL,
    return_to_sales_mode character varying(20) DEFAULT 'manual'::character varying NOT NULL,
    signature_gate character varying(20) DEFAULT 'hard'::character varying NOT NULL,
    nda_requires_internal_approval boolean DEFAULT false NOT NULL,
    nda_resubmit_required boolean DEFAULT true NOT NULL,
    msa_resubmit_required boolean DEFAULT false NOT NULL,
    sow_resubmit_required boolean DEFAULT false NOT NULL,
    order_form_resubmit_required boolean DEFAULT false NOT NULL,
    amendment_resubmit_required boolean DEFAULT false NOT NULL,
    custom_resubmit_required boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: contract_workflow_config_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.contract_workflow_config_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: contract_workflow_config_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.contract_workflow_config_id_seq OWNED BY public.contract_workflow_config.id;


--
-- Name: contracts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.contracts (
    id integer NOT NULL,
    org_id integer NOT NULL,
    deal_id integer,
    parent_contract_id integer,
    title character varying(255) NOT NULL,
    contract_type character varying(50) DEFAULT 'custom'::character varying NOT NULL,
    status character varying(50) DEFAULT 'draft'::character varying NOT NULL,
    legal_queue boolean DEFAULT true NOT NULL,
    legal_assignee_id integer,
    internal_approval_status character varying(20) DEFAULT 'not_started'::character varying NOT NULL,
    value numeric(15,2),
    currency character varying(10) DEFAULT 'USD'::character varying NOT NULL,
    customer_legal_name character varying(255),
    company_entity character varying(100),
    arr_impact boolean DEFAULT false NOT NULL,
    esign_provider character varying(30),
    esign_envelope_id character varying(255),
    esign_status character varying(50),
    document_url text,
    document_provider character varying(30),
    effective_date date,
    expiry_date date,
    owner_id integer NOT NULL,
    created_by integer NOT NULL,
    metadata jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    deleted_at timestamp with time zone,
    esign_request_id text,
    esign_credential_source text,
    include_full_dpa boolean DEFAULT false,
    termination_for_convenience boolean DEFAULT false,
    tfc_start_date date,
    tfc_end_date date,
    special_terms text,
    agreement_end_date date,
    amendment_subtype text,
    legal_owner_type text,
    customer_initiated_signing boolean DEFAULT false,
    executed_document_version_id integer,
    review_sub_status text,
    playbook_id integer,
    CONSTRAINT chk_contracts_review_sub_status CHECK (((review_sub_status IS NULL) OR (review_sub_status = ANY (ARRAY['with_legal'::text, 'with_sales'::text, 'with_customer'::text]))))
);


--
-- Name: COLUMN contracts.status; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.contracts.status IS 'State machine: draft | in_review | in_signatures | pending_booking | signed | active | expired | terminated | amended | cancelled | void(legacy)';


--
-- Name: COLUMN contracts.legal_assignee_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.contracts.legal_assignee_id IS 'FK to users.id — named legal team member currently assigned. NULL = in queue.';


--
-- Name: COLUMN contracts.company_entity; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.contracts.company_entity IS 'us | uk | de — legal entity of the selling company';


--
-- Name: COLUMN contracts.legal_owner_type; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.contracts.legal_owner_type IS 'legal_queue | legal_person | sales | customer';


--
-- Name: COLUMN contracts.review_sub_status; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.contracts.review_sub_status IS 'Only populated when status = in_review.
   with_legal: legal team has it (queue or named assignee).
   with_sales: returned to sales rep for changes or information.
   with_customer: current draft sent to customer for review; back-and-forth allowed.';


--
-- Name: contracts_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.contracts_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: contracts_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.contracts_id_seq OWNED BY public.contracts.id;


--
-- Name: conversation_bindings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.conversation_bindings (
    id integer NOT NULL,
    org_id integer NOT NULL,
    channel text NOT NULL,
    thread_ref text NOT NULL,
    binding_mode text NOT NULL,
    handover_id integer,
    bound_account_id integer,
    bound_by integer,
    bound_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT conv_bindings_channel_chk CHECK ((channel = ANY (ARRAY['whatsapp'::text, 'slack'::text, 'teams'::text, 'gchat'::text, 'email'::text]))),
    CONSTRAINT conv_bindings_mode_chk CHECK ((binding_mode = ANY (ARRAY['project'::text, 'account'::text, 'pool'::text]))),
    CONSTRAINT conv_bindings_shape_chk CHECK ((((binding_mode = 'project'::text) AND (handover_id IS NOT NULL) AND (bound_account_id IS NULL)) OR ((binding_mode = 'account'::text) AND (bound_account_id IS NOT NULL) AND (handover_id IS NULL)) OR ((binding_mode = 'pool'::text) AND (handover_id IS NULL) AND (bound_account_id IS NULL))))
);


--
-- Name: TABLE conversation_bindings; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.conversation_bindings IS 'How a conversation is organised: around a project, around an account (a vendor group), or as a pool of projects (an internal group). ABSENCE of a row means legacy behaviour — the channel''s own thread project, if any — NOT pool. Keyed on the channel''s external thread id so the same machinery serves WhatsApp, Slack, Teams and email.';


--
-- Name: COLUMN conversation_bindings.thread_ref; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.conversation_bindings.thread_ref IS 'The channel''s own external thread id as text: WhatsApp group JID (whatsapp_threads.wa_group_id) or phone for a direct thread, Slack channel id, Teams conversation id, email conversation_id. Never a local integer id.';


--
-- Name: COLUMN conversation_bindings.binding_mode; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.conversation_bindings.binding_mode IS 'project = fixed project, messages inherit it (today''s behaviour). account = organised around a vendor/partner account; the project is per message and the candidate set is DERIVED. pool = an internal group discussing several projects; candidates are DECLARED by a human at bind time. For account and pool the attribution chain runs reply-context only and then stops — an entity-scoped message lands unassigned rather than guessed.';


--
-- Name: conversation_bindings_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.conversation_bindings_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: conversation_bindings_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.conversation_bindings_id_seq OWNED BY public.conversation_bindings.id;


--
-- Name: conversation_project_candidates; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.conversation_project_candidates (
    id integer NOT NULL,
    org_id integer NOT NULL,
    binding_id integer NOT NULL,
    handover_id integer NOT NULL,
    source text DEFAULT 'declared'::text NOT NULL,
    declared_by integer,
    declared_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT conv_candidates_source_chk CHECK ((source = ANY (ARRAY['declared'::text, 'derived'::text])))
);


--
-- Name: TABLE conversation_project_candidates; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.conversation_project_candidates IS 'The two-to-five projects a message in an entity-scoped thread could plausibly be about. Narrowing from every active project in the org is what makes deterministic mention matching (Phase 4) a primary mechanism rather than a marginal precision play. Phase 1 WRITES this table and reads it nowhere — nothing attributes off it until Phase 3.';


--
-- Name: COLUMN conversation_project_candidates.source; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.conversation_project_candidates.source IS 'derived = computed from the account''s vendor/partner relationship at bind time (account mode). declared = named by a human (pool mode). Kept because a stale derived set and a deliberate human one need different remedies.';


--
-- Name: conversation_project_candidates_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.conversation_project_candidates_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: conversation_project_candidates_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.conversation_project_candidates_id_seq OWNED BY public.conversation_project_candidates.id;


--
-- Name: conversation_starters; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.conversation_starters (
    id integer NOT NULL,
    contact_id integer,
    text text NOT NULL,
    relevance_score numeric(3,2),
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    expires_at timestamp without time zone
);


--
-- Name: conversation_starters_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.conversation_starters_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: conversation_starters_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.conversation_starters_id_seq OWNED BY public.conversation_starters.id;


--
-- Name: crm_connections; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.crm_connections (
    id integer NOT NULL,
    org_id integer NOT NULL,
    client_id integer,
    crm_type character varying(50) NOT NULL,
    purpose character varying(50) DEFAULT 'standard'::character varying NOT NULL,
    integration_id integer,
    credentials jsonb,
    instance_url character varying(500),
    settings jsonb DEFAULT '{}'::jsonb NOT NULL,
    status character varying(50) DEFAULT 'pending'::character varying NOT NULL,
    write_back_enabled boolean DEFAULT false NOT NULL,
    sync_status character varying(50) DEFAULT 'idle'::character varying NOT NULL,
    last_sync_at timestamp with time zone,
    last_sync_error text,
    connected_by integer,
    connected_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT crm_connections_credential_mode_check CHECK (((integration_id IS NOT NULL) OR (credentials IS NOT NULL) OR ((status)::text = 'pending'::text))),
    CONSTRAINT crm_connections_crm_type_check CHECK (((crm_type)::text = ANY ((ARRAY['salesforce'::character varying, 'hubspot'::character varying])::text[]))),
    CONSTRAINT crm_connections_purpose_check CHECK (((purpose)::text = ANY ((ARRAY['standard'::character varying, 'assessment'::character varying])::text[])))
);


--
-- Name: TABLE crm_connections; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.crm_connections IS 'First-class CRM connections. client_id NULL = org-level (migrated from org_integrations, credentials resolved via integration_id pointer). client_id set = client-scoped connection with its own credentials (Phase 3). Introduced 2026_60 for the Baseline+Assessment build.';


--
-- Name: COLUMN crm_connections.credentials; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.crm_connections.credentials IS 'App-layer-encrypted tokens for self-contained (client-scoped) connections. NULL when integration_id is set. Never log this column.';


--
-- Name: crm_connections_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.crm_connections_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: crm_connections_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.crm_connections_id_seq OWNED BY public.crm_connections.id;


--
-- Name: crm_schema_snapshots; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.crm_schema_snapshots (
    id integer NOT NULL,
    org_id integer NOT NULL,
    client_id integer,
    connection_id integer NOT NULL,
    crm_type character varying(50) NOT NULL,
    captured_at timestamp with time zone DEFAULT now() NOT NULL,
    status character varying(50) DEFAULT 'pending'::character varying NOT NULL,
    schema jsonb,
    warnings jsonb,
    error_detail text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT crm_schema_snapshots_crm_type_check CHECK (((crm_type)::text = ANY ((ARRAY['salesforce'::character varying, 'hubspot'::character varying])::text[]))),
    CONSTRAINT crm_schema_snapshots_frozen_payload_check CHECK ((((status)::text <> 'frozen'::text) OR (schema IS NOT NULL))),
    CONSTRAINT crm_schema_snapshots_status_check CHECK (((status)::text = ANY ((ARRAY['pending'::character varying, 'computing'::character varying, 'frozen'::character varying, 'failed'::character varying])::text[])))
);


--
-- Name: TABLE crm_schema_snapshots; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.crm_schema_snapshots IS 'Frozen CRM schema discovery: custom fields with fill rates, stage definitions from the CRM''s own metadata (OpportunityStage / HubSpot pipelines), validation rules, automation inventory. Grounds stage-mapping approval and the config-debt findings. Same freeze contract as baseline_snapshots. Introduced 2026_61.';


--
-- Name: crm_schema_snapshots_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.crm_schema_snapshots_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: crm_schema_snapshots_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.crm_schema_snapshots_id_seq OWNED BY public.crm_schema_snapshots.id;


--
-- Name: custom_field_defs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.custom_field_defs (
    id integer NOT NULL,
    org_id integer NOT NULL,
    campaign_id integer,
    target_entity character varying(20) NOT NULL,
    field_key character varying(100) NOT NULL,
    label character varying(200),
    field_type character varying(20) DEFAULT 'text'::character varying NOT NULL,
    picklist_options jsonb DEFAULT '[]'::jsonb NOT NULL,
    display_order integer DEFAULT 0 NOT NULL,
    active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT custom_field_defs_field_type_check CHECK (((field_type)::text = ANY ((ARRAY['text'::character varying, 'number'::character varying, 'date'::character varying, 'boolean'::character varying, 'picklist'::character varying])::text[]))),
    CONSTRAINT custom_field_defs_target_entity_check CHECK (((target_entity)::text = ANY ((ARRAY['account'::character varying, 'prospect'::character varying])::text[])))
);


--
-- Name: custom_field_defs_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.custom_field_defs_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: custom_field_defs_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.custom_field_defs_id_seq OWNED BY public.custom_field_defs.id;


--
-- Name: daily_activity_types; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.daily_activity_types (
    id integer NOT NULL,
    org_id integer NOT NULL,
    key text NOT NULL,
    label text NOT NULL,
    is_system boolean DEFAULT false NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    merged_into_key text,
    sort_order integer DEFAULT 100 NOT NULL,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_dat_merge_shape CHECK ((((status = 'merged'::text) AND (merged_into_key IS NOT NULL)) OR ((status <> 'merged'::text) AND (merged_into_key IS NULL)))),
    CONSTRAINT chk_dat_status CHECK ((status = ANY (ARRAY['active'::text, 'candidate'::text, 'merged'::text, 'retired'::text])))
);


--
-- Name: TABLE daily_activity_types; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.daily_activity_types IS 'Org-configurable activity vocabulary for daily work tracking. Modelled on team_dimensions: system entries are seeded per org, renameable and deactivatable but never deleted. As of 2026_131.';


--
-- Name: COLUMN daily_activity_types.status; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.daily_activity_types.status IS 'active: in the shared list, offered by every picker. candidate: proposed by a member via "Other", usable by them while it waits for a manager. merged: folded into merged_into_key; never offered, kept so historical entries still resolve. retired: deliberately taken out of circulation. Never offered in a picker, kept so historical entries still resolve. Reversible — see 2026_134.';


--
-- Name: daily_activity_types_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.daily_activity_types_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: daily_activity_types_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.daily_activity_types_id_seq OWNED BY public.daily_activity_types.id;


--
-- Name: daily_work_entries; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.daily_work_entries (
    id integer NOT NULL,
    org_id integer NOT NULL,
    item_id integer NOT NULL,
    user_id integer NOT NULL,
    entry_date date NOT NULL,
    description text NOT NULL,
    next_steps text,
    day_stage text NOT NULL,
    department_team_id integer,
    activity_type_key text,
    anchor_kind text,
    anchor_id integer,
    is_continuation boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    last_edited_by integer,
    account_id integer,
    written_on date,
    CONSTRAINT chk_dwen_anchor_shape CHECK ((((anchor_kind IS NULL) AND (anchor_id IS NULL)) OR ((anchor_kind IS NOT NULL) AND (anchor_id IS NOT NULL)))),
    CONSTRAINT chk_dwen_day_stage CHECK ((day_stage = ANY (ARRAY['yet_to_start'::text, 'in_progress'::text, 'in_review'::text, 'completed'::text, 'dropped'::text]))),
    CONSTRAINT chk_dwen_description_len CHECK ((length(description) <= 2000)),
    CONSTRAINT chk_dwen_description_not_blank CHECK ((btrim(description) <> ''::text)),
    CONSTRAINT chk_dwen_next_steps_len CHECK (((next_steps IS NULL) OR (length(next_steps) <= 2000))),
    CONSTRAINT daily_work_entries_written_on_not_before_entry CHECK (((written_on IS NULL) OR (written_on >= entry_date)))
);


--
-- Name: COLUMN daily_work_entries.entry_date; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.daily_work_entries.entry_date IS 'The OWNER''s local date, resolved at write from users.timezone -> org calendar -> UTC. Stored as a date so the day cannot be re-derived differently later. As of 2026_131.';


--
-- Name: COLUMN daily_work_entries.account_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.daily_work_entries.account_id IS 'Snapshot copied from the item at write time. Account filters read THIS column, not the item and not a join, so a project re-parented later cannot move work that was already logged.';


--
-- Name: COLUMN daily_work_entries.written_on; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.daily_work_entries.written_on IS 'Author local date at save time. NULL or = entry_date means written the same day; later than entry_date means backfilled within the allowed window. Set once at insert and left alone by later edits to the same entry, so it records when the day was first written up, not when it was last touched.';


--
-- Name: daily_work_entries_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.daily_work_entries_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: daily_work_entries_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.daily_work_entries_id_seq OWNED BY public.daily_work_entries.id;


--
-- Name: daily_work_exceptions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.daily_work_exceptions (
    id integer NOT NULL,
    org_id integer NOT NULL,
    user_id integer NOT NULL,
    exception_date date NOT NULL,
    reason text NOT NULL,
    requested_by integer,
    approved_by integer,
    approved_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_dwe_approval_shape CHECK ((((approved_by IS NULL) AND (approved_at IS NULL)) OR ((approved_by IS NOT NULL) AND (approved_at IS NOT NULL)))),
    CONSTRAINT chk_dwe_reason_not_blank CHECK ((btrim(reason) <> ''::text))
);


--
-- Name: daily_work_exceptions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.daily_work_exceptions_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: daily_work_exceptions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.daily_work_exceptions_id_seq OWNED BY public.daily_work_exceptions.id;


--
-- Name: daily_work_items; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.daily_work_items (
    id integer NOT NULL,
    org_id integer NOT NULL,
    owner_user_id integer NOT NULL,
    kind text NOT NULL,
    title text NOT NULL,
    activity_type_key text,
    anchor_kind text,
    anchor_id integer,
    status text NOT NULL,
    department_team_id integer,
    created_by integer,
    assigned_by integer,
    opened_on date DEFAULT CURRENT_DATE NOT NULL,
    closed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    account_id integer,
    target_date date,
    play_instance_id integer,
    CONSTRAINT chk_dwi_anchor_kind CHECK (((anchor_kind IS NULL) OR (anchor_kind = ANY (ARRAY['handover'::text, 'account'::text, 'campaign'::text])))),
    CONSTRAINT chk_dwi_anchor_shape CHECK ((((anchor_kind IS NULL) AND (anchor_id IS NULL)) OR ((anchor_kind IS NOT NULL) AND (anchor_id IS NOT NULL)))),
    CONSTRAINT chk_dwi_kind CHECK ((kind = ANY (ARRAY['recurring'::text, 'assigned'::text]))),
    CONSTRAINT chk_dwi_linked_is_assigned CHECK (((play_instance_id IS NULL) OR (kind = 'assigned'::text))),
    CONSTRAINT chk_dwi_status_by_kind CHECK ((((kind = 'assigned'::text) AND (status = ANY (ARRAY['yet_to_start'::text, 'in_progress'::text, 'in_review'::text, 'completed'::text, 'dropped'::text, 'moved'::text]))) OR ((kind = 'recurring'::text) AND (status = ANY (ARRAY['active'::text, 'retired'::text]))))),
    CONSTRAINT chk_dwi_target_date_kind CHECK (((target_date IS NULL) OR (kind = 'assigned'::text))),
    CONSTRAINT chk_dwi_title_not_blank CHECK ((btrim(title) <> ''::text))
);


--
-- Name: COLUMN daily_work_items.anchor_kind; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.daily_work_items.anchor_kind IS 'Soft polymorphic reference: handover | account | campaign. Text rather than an FK so the vocabulary can grow without cascading changes, per the account_teams.dimension precedent. As of 2026_131.';


--
-- Name: COLUMN daily_work_items.status; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.daily_work_items.status IS 'assigned: yet_to_start | in_progress | in_review | completed | dropped | moved. recurring: active | retired. moved (2026_142) = this item''s work was moved onto a project task by an approved move request; the item is closed and its remaining entries are history. Any read that lists CLOSED statuses by name must include moved, or a moved item reads as open.';


--
-- Name: COLUMN daily_work_items.account_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.daily_work_items.account_id IS 'Snapshot, resolved once at write from the anchor. NEVER re-derive by joining: sales_handovers.account_id is mutable and a live join would rewrite closed history. NULL means internal work or unattributed.';


--
-- Name: COLUMN daily_work_items.target_date; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.daily_work_items.target_date IS 'ADVISORY. Display and sort only. Generates no status, no notification, and no overdue state anywhere. Recurring work cannot carry one.';


--
-- Name: COLUMN daily_work_items.play_instance_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.daily_work_items.play_instance_id IS 'The project task this item tracks. NULL for ordinary items. Set once at creation and never moved: the link cannot be severed or repointed, because a second way for the project record and the person''s log to disagree is exactly what one shared row exists to prevent. As of 2026_136.';


--
-- Name: daily_work_items_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.daily_work_items_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: daily_work_items_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.daily_work_items_id_seq OWNED BY public.daily_work_items.id;


--
-- Name: daily_work_move_approvals; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.daily_work_move_approvals (
    id integer NOT NULL,
    org_id integer NOT NULL,
    request_id integer NOT NULL,
    batch_id integer NOT NULL,
    handover_id integer NOT NULL,
    role text NOT NULL,
    decision text DEFAULT 'pending'::text NOT NULL,
    decided_by integer,
    decided_at timestamp with time zone,
    reason text,
    placement text,
    existing_play_instance_id integer,
    new_task jsonb,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_dwma_decided_shape CHECK (((decision = 'pending'::text) = (decided_at IS NULL))),
    CONSTRAINT chk_dwma_decision CHECK ((decision = ANY (ARRAY['pending'::text, 'approved'::text, 'rejected'::text]))),
    CONSTRAINT chk_dwma_new_task_shape CHECK (((new_task IS NULL) OR (placement = 'new_task'::text))),
    CONSTRAINT chk_dwma_placement CHECK (((placement IS NULL) OR ((role = 'target'::text) AND (placement = ANY (ARRAY['existing_task'::text, 'new_task'::text]))))),
    CONSTRAINT chk_dwma_rejection_reason CHECK (((decision <> 'rejected'::text) OR ((reason IS NOT NULL) AND (btrim(reason) <> ''::text)))),
    CONSTRAINT chk_dwma_role CHECK ((role = ANY (ARRAY['target'::text, 'source'::text])))
);


--
-- Name: daily_work_move_approvals_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.daily_work_move_approvals_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: daily_work_move_approvals_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.daily_work_move_approvals_id_seq OWNED BY public.daily_work_move_approvals.id;


--
-- Name: daily_work_move_batches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.daily_work_move_batches (
    id integer NOT NULL,
    org_id integer NOT NULL,
    request_id integer NOT NULL,
    batch_no integer NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    added_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    decided_at timestamp with time zone,
    executed_at timestamp with time zone,
    CONSTRAINT chk_dwmb_batch_no CHECK ((batch_no >= 1)),
    CONSTRAINT chk_dwmb_decided_shape CHECK (((status = 'pending'::text) = (decided_at IS NULL))),
    CONSTRAINT chk_dwmb_executed_shape CHECK (((status = 'approved'::text) = (executed_at IS NOT NULL))),
    CONSTRAINT chk_dwmb_status CHECK ((status = ANY (ARRAY['pending'::text, 'approved'::text, 'rejected'::text, 'withdrawn'::text])))
);


--
-- Name: daily_work_move_batches_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.daily_work_move_batches_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: daily_work_move_batches_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.daily_work_move_batches_id_seq OWNED BY public.daily_work_move_batches.id;


--
-- Name: daily_work_move_entries; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.daily_work_move_entries (
    id integer NOT NULL,
    org_id integer NOT NULL,
    request_id integer NOT NULL,
    batch_id integer NOT NULL,
    entry_id integer,
    selected boolean DEFAULT true NOT NULL,
    unticked_by integer,
    unticked_at timestamp with time zone,
    unticked_for_handover_id integer,
    outcome text DEFAULT 'pending'::text NOT NULL,
    target_entry_id integer,
    left_out_reason text,
    moved_at timestamp with time zone,
    needs_edit boolean DEFAULT false NOT NULL,
    needs_edit_cleared_by integer,
    needs_edit_cleared_at timestamp with time zone,
    copied_evidence jsonb,
    copied_notes jsonb,
    snap_item_id integer NOT NULL,
    snap_entry_date date NOT NULL,
    snap_description text NOT NULL,
    snap_next_steps text,
    snap_day_stage text NOT NULL,
    snap_activity_type_key text,
    snap_anchor_kind text,
    snap_anchor_id integer,
    snap_account_id integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_dwme_copies_shape CHECK ((((copied_evidence IS NULL) AND (copied_notes IS NULL)) OR (outcome = 'merged'::text))),
    CONSTRAINT chk_dwme_left_out_reason CHECK (((outcome <> 'left_out_too_long'::text) OR ((left_out_reason IS NOT NULL) AND (btrim(left_out_reason) <> ''::text)))),
    CONSTRAINT chk_dwme_moved_shape CHECK (((outcome = ANY (ARRAY['moved'::text, 'merged'::text])) = (moved_at IS NOT NULL))),
    CONSTRAINT chk_dwme_needs_edit_shape CHECK ((((NOT needs_edit) AND (needs_edit_cleared_at IS NULL)) OR ((outcome = 'merged'::text) AND (NOT (needs_edit AND (needs_edit_cleared_at IS NOT NULL)))))),
    CONSTRAINT chk_dwme_outcome CHECK ((outcome = ANY (ARRAY['pending'::text, 'moved'::text, 'merged'::text, 'left_out_too_long'::text, 'excluded'::text]))),
    CONSTRAINT chk_dwme_unticked_outcome CHECK ((selected OR (outcome = ANY (ARRAY['pending'::text, 'excluded'::text])))),
    CONSTRAINT chk_dwme_unticked_shape CHECK ((selected = (unticked_at IS NULL)))
);


--
-- Name: daily_work_move_entries_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.daily_work_move_entries_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: daily_work_move_entries_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.daily_work_move_entries_id_seq OWNED BY public.daily_work_move_entries.id;


--
-- Name: daily_work_move_requests; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.daily_work_move_requests (
    id integer NOT NULL,
    org_id integer NOT NULL,
    item_id integer NOT NULL,
    owner_user_id integer NOT NULL,
    requested_by integer,
    target_handover_id integer NOT NULL,
    note text,
    status text DEFAULT 'pending'::text NOT NULL,
    is_open boolean DEFAULT true NOT NULL,
    placement text,
    play_instance_id integer,
    decided_at timestamp with time zone,
    executed_at timestamp with time zone,
    recurring_decision text,
    recurring_decided_by integer,
    recurring_decided_at timestamp with time zone,
    withdrawn_by integer,
    withdrawn_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_dwmr_approved_shape CHECK (((status <> 'approved'::text) OR ((placement IS NOT NULL) AND (play_instance_id IS NOT NULL) AND (decided_at IS NOT NULL) AND (executed_at IS NOT NULL)))),
    CONSTRAINT chk_dwmr_open_shape CHECK ((((status = 'pending'::text) AND is_open) OR ((status = ANY (ARRAY['rejected'::text, 'withdrawn'::text])) AND (NOT is_open)) OR (status = 'approved'::text))),
    CONSTRAINT chk_dwmr_pending_shape CHECK (((status <> 'pending'::text) OR ((placement IS NULL) AND (play_instance_id IS NULL) AND (executed_at IS NULL)))),
    CONSTRAINT chk_dwmr_placement CHECK (((placement IS NULL) OR (placement = ANY (ARRAY['existing_task'::text, 'new_task'::text])))),
    CONSTRAINT chk_dwmr_recurring_decided_shape CHECK (((recurring_decision = ANY (ARRAY['retired'::text, 'kept'::text])) = (recurring_decided_at IS NOT NULL))),
    CONSTRAINT chk_dwmr_recurring_decision CHECK (((recurring_decision IS NULL) OR (recurring_decision = ANY (ARRAY['pending'::text, 'retired'::text, 'kept'::text])))),
    CONSTRAINT chk_dwmr_rejected_shape CHECK (((status <> 'rejected'::text) OR (decided_at IS NOT NULL))),
    CONSTRAINT chk_dwmr_status CHECK ((status = ANY (ARRAY['pending'::text, 'approved'::text, 'rejected'::text, 'withdrawn'::text]))),
    CONSTRAINT chk_dwmr_withdrawn_shape CHECK (((status = 'withdrawn'::text) = (withdrawn_at IS NOT NULL)))
);


--
-- Name: TABLE daily_work_move_requests; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.daily_work_move_requests IS 'A request to move one daily work item onto a task in one project or initiative, decided by that project''s manager and by the manager of any other timeboxed project the moving work is tagged to. As of 2026_142.';


--
-- Name: COLUMN daily_work_move_requests.is_open; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.daily_work_move_requests.is_open IS 'True while anything about the request is undecided: batch 1 pending, or a later batch pending after batch 1 moved. uq_dwmr_one_open_per_item keys on it. Pinned to status by chk_dwmr_open_shape except for approved requests, which the service closes when their last pending batch is decided.';


--
-- Name: daily_work_move_requests_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.daily_work_move_requests_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: daily_work_move_requests_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.daily_work_move_requests_id_seq OWNED BY public.daily_work_move_requests.id;


--
-- Name: daily_work_schedules; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.daily_work_schedules (
    id integer NOT NULL,
    org_id integer NOT NULL,
    user_id integer NOT NULL,
    weekday_mask smallint DEFAULT 31 NOT NULL,
    holiday_calendar_id integer,
    effective_from date NOT NULL,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_dws_weekday_mask CHECK (((weekday_mask > 0) AND (weekday_mask <= 127)))
);


--
-- Name: COLUMN daily_work_schedules.weekday_mask; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.daily_work_schedules.weekday_mask IS '7-bit mask, bit 0 = Monday .. bit 6 = Sunday. Mon-Fri = 31. As of 2026_131.';


--
-- Name: daily_work_schedules_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.daily_work_schedules_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: daily_work_schedules_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.daily_work_schedules_id_seq OWNED BY public.daily_work_schedules.id;


--
-- Name: deal_activities; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.deal_activities (
    id integer NOT NULL,
    deal_id integer,
    user_id integer,
    activity_type character varying(50) NOT NULL,
    description text,
    metadata jsonb,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP
);


--
-- Name: deal_activities_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.deal_activities_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: deal_activities_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.deal_activities_id_seq OWNED BY public.deal_activities.id;


--
-- Name: deal_contacts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.deal_contacts (
    deal_id integer NOT NULL,
    contact_id integer NOT NULL,
    role character varying(50) DEFAULT 'other'::character varying,
    is_primary boolean DEFAULT false
);


--
-- Name: COLUMN deal_contacts.role; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.deal_contacts.role IS 'Key into contact_roles where side = ''customer'', same vocabulary as project_contacts.role. Validated in the service layer.';


--
-- Name: deal_health_config; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.deal_health_config (
    id integer NOT NULL,
    user_id integer NOT NULL,
    weight_close_date integer DEFAULT 20,
    weight_buyer_engagement integer DEFAULT 25,
    weight_process integer DEFAULT 15,
    weight_deal_size integer DEFAULT 10,
    weight_competitive integer DEFAULT 15,
    weight_momentum integer DEFAULT 15,
    param_weights jsonb DEFAULT '{"1c_buyer_event": 10, "5a_competitive": -20, "2b_exec_meeting": 15, "1b_close_slipped": -20, "3a_legal_engaged": 25, "4b_deal_expanded": 15, "6b_slow_response": -15, "2a_economic_buyer": 20, "2c_multi_threaded": 10, "4c_scope_approved": 20, "6a_no_meeting_14d": -25, "1a_close_confirmed": 15, "3b_security_review": 20, "4a_value_vs_segment": -15, "5c_discount_pending": -10, "5b_price_sensitivity": -15}'::jsonb,
    threshold_healthy integer DEFAULT 80,
    threshold_watch integer DEFAULT 50,
    exec_titles jsonb DEFAULT '["CEO", "CTO", "CFO", "COO", "CMO", "CRO", "VP", "SVP", "EVP", "President", "Director", "Managing Director", "Head of", "Chief"]'::jsonb,
    legal_titles jsonb DEFAULT '["Legal", "Counsel", "Attorney", "Contract", "Compliance", "General Counsel"]'::jsonb,
    procurement_titles jsonb DEFAULT '["Procurement", "Purchasing", "Vendor", "Supply Chain", "Sourcing", "Buyer"]'::jsonb,
    security_titles jsonb DEFAULT '["CISO", "Security", "InfoSec", "IT Director", "Information Technology", "Systems", "Infrastructure", "Network"]'::jsonb,
    segment_avg_smb integer DEFAULT 10000,
    segment_avg_midmarket integer DEFAULT 35000,
    segment_avg_enterprise integer DEFAULT 100000,
    segment_size_multiplier numeric(3,1) DEFAULT 2.0,
    no_meeting_days integer DEFAULT 14,
    response_time_multiplier numeric(3,1) DEFAULT 1.5,
    multi_thread_min_contacts integer DEFAULT 2,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    ai_enabled boolean DEFAULT true,
    ai_enabled_updated_at timestamp without time zone,
    params_enabled jsonb DEFAULT '{"1c_buyer_event": true, "5a_competitive": true, "2b_exec_meeting": true, "1b_close_slipped": true, "3a_legal_engaged": true, "4b_deal_expanded": true, "6b_slow_response": true, "2a_economic_buyer": true, "2c_multi_threaded": true, "4c_scope_approved": true, "6a_no_meeting_14d": true, "1a_close_confirmed": true, "3b_security_review": true, "4a_value_vs_segment": true, "5c_discount_pending": true, "5b_price_sensitivity": true}'::jsonb,
    org_id integer NOT NULL
);


--
-- Name: deal_health_config_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.deal_health_config_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: deal_health_config_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.deal_health_config_id_seq OWNED BY public.deal_health_config.id;


--
-- Name: deal_play_assignees; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.deal_play_assignees (
    id integer NOT NULL,
    instance_id integer NOT NULL,
    user_id integer NOT NULL,
    role_id integer,
    assigned_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: deal_play_assignees_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.deal_play_assignees_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: deal_play_assignees_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.deal_play_assignees_id_seq OWNED BY public.deal_play_assignees.id;


--
-- Name: deal_play_instances; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.deal_play_instances (
    id integer NOT NULL,
    deal_id integer,
    org_id integer NOT NULL,
    play_id integer,
    stage_key text NOT NULL,
    title text NOT NULL,
    description text,
    channel text,
    priority text DEFAULT 'medium'::text,
    execution_type text DEFAULT 'parallel'::text NOT NULL,
    is_gate boolean DEFAULT false NOT NULL,
    due_date date,
    sort_order integer DEFAULT 0 NOT NULL,
    status text DEFAULT 'not_started'::text NOT NULL,
    is_manual boolean DEFAULT false NOT NULL,
    overridden_by integer,
    completed_at timestamp with time zone,
    completed_by integer,
    action_id integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    playbook_id integer,
    due_anchor character varying(20) DEFAULT 'created'::character varying NOT NULL,
    completion_note text,
    completion_evidence jsonb,
    owner_user_id integer,
    handover_id integer,
    CONSTRAINT deal_play_instances_owner_chk CHECK ((((deal_id IS NOT NULL) AND (handover_id IS NULL)) OR ((deal_id IS NULL) AND (handover_id IS NOT NULL)))),
    CONSTRAINT deal_play_instances_status_check CHECK ((status = ANY (ARRAY['not_started'::text, 'in_progress'::text, 'blocked'::text, 'snoozed'::text, 'completed'::text, 'skipped'::text, 'cancelled'::text])))
);


--
-- Name: COLUMN deal_play_instances.owner_user_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.deal_play_instances.owner_user_id IS 'Person accountable for this checklist item on the handover. NULL = unassigned; role/queue routing (playbook_plays.role_id → PlayRouteResolver) still applies.';


--
-- Name: COLUMN deal_play_instances.handover_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.deal_play_instances.handover_id IS 'Set when the play belongs to a project rather than a deal. Exactly one of deal_id / handover_id is non-null.';


--
-- Name: deal_play_instances_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.deal_play_instances_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: deal_play_instances_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.deal_play_instances_id_seq OWNED BY public.deal_play_instances.id;


--
-- Name: deal_products; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.deal_products (
    id integer NOT NULL,
    org_id integer NOT NULL,
    deal_id integer NOT NULL,
    product_id integer,
    product_name character varying(200) NOT NULL,
    category_name character varying(120),
    quantity numeric(12,2) DEFAULT 1 NOT NULL,
    unit_price numeric(14,2) DEFAULT 0 NOT NULL,
    discount_pct numeric(5,2) DEFAULT 0 NOT NULL,
    total_value numeric(16,2) GENERATED ALWAYS AS (((quantity * unit_price) * ((1)::numeric - (discount_pct / (100)::numeric)))) STORED,
    contract_term integer,
    effective_date date,
    renewal_date date,
    revenue_type character varying(20) DEFAULT 'one_time'::character varying NOT NULL,
    notes text,
    sort_order integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    group_path text,
    CONSTRAINT deal_products_discount_pct_check CHECK (((discount_pct >= (0)::numeric) AND (discount_pct <= (100)::numeric))),
    CONSTRAINT deal_products_revenue_type_check CHECK (((revenue_type)::text = ANY ((ARRAY['one_time'::character varying, 'recurring'::character varying])::text[])))
);


--
-- Name: deal_products_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.deal_products_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: deal_products_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.deal_products_id_seq OWNED BY public.deal_products.id;


--
-- Name: org_roles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.org_roles (
    id integer NOT NULL,
    org_id integer NOT NULL,
    name text NOT NULL,
    key text NOT NULL,
    is_system boolean DEFAULT false NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    sort_order integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: deal_roles; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.deal_roles AS
 SELECT id,
    org_id,
    name,
    key,
    is_system,
    is_active,
    sort_order,
    created_at
   FROM public.org_roles;


--
-- Name: deal_stage_history; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.deal_stage_history (
    id bigint NOT NULL,
    org_id integer NOT NULL,
    deal_id integer,
    crm_deal_id character varying(100),
    from_stage character varying(255),
    to_stage character varying(255) NOT NULL,
    changed_at timestamp with time zone NOT NULL,
    source character varying(50) DEFAULT 'sync'::character varying NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT deal_stage_history_deal_ref_check CHECK (((deal_id IS NOT NULL) OR (crm_deal_id IS NOT NULL))),
    CONSTRAINT deal_stage_history_source_check CHECK (((source)::text = ANY ((ARRAY['sync'::character varying, 'manual'::character varying, 'crm_history_import'::character varying])::text[])))
);


--
-- Name: TABLE deal_stage_history; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.deal_stage_history IS 'Deal stage transition ledger. sync/manual rows are written at the deal upsert choke point from 2026_61 onward; crm_history_import rows are the one-shot baseline backfill (OpportunityHistory / HubSpot dealstage history). Post-baseline deltas read this table, never the CRM. Introduced 2026_61.';


--
-- Name: deal_stage_history_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.deal_stage_history_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: deal_stage_history_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.deal_stage_history_id_seq OWNED BY public.deal_stage_history.id;


--
-- Name: deal_team_members; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.deal_team_members (
    id integer NOT NULL,
    deal_id integer NOT NULL,
    org_id integer NOT NULL,
    user_id integer NOT NULL,
    role_id integer,
    custom_role text,
    added_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: deal_team_members_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.deal_team_members_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: deal_team_members_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.deal_team_members_id_seq OWNED BY public.deal_team_members.id;


--
-- Name: deal_value_history; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.deal_value_history (
    id integer NOT NULL,
    deal_id integer NOT NULL,
    user_id integer NOT NULL,
    old_value numeric(12,2),
    new_value numeric(12,2),
    changed_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP
);


--
-- Name: deal_value_history_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.deal_value_history_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: deal_value_history_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.deal_value_history_id_seq OWNED BY public.deal_value_history.id;


--
-- Name: deals; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.deals (
    id integer NOT NULL,
    account_id integer,
    owner_id integer,
    name character varying(255) NOT NULL,
    value numeric(12,2) NOT NULL,
    stage character varying(50) NOT NULL,
    health character varying(20) DEFAULT 'healthy'::character varying,
    expected_close_date date,
    probability integer DEFAULT 50,
    notes text,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    closed_at timestamp without time zone,
    close_date date,
    deleted_at timestamp without time zone,
    user_id integer,
    original_close_date date,
    close_date_push_count integer DEFAULT 0,
    external_crm_type character varying(50),
    external_crm_deal_id character varying(255),
    external_crm_close_date date,
    close_date_user_confirmed boolean DEFAULT false,
    close_date_user_confirmed_at timestamp without time zone,
    buyer_event_user_confirmed boolean DEFAULT false,
    buyer_event_description character varying(500),
    economic_buyer_contact_id integer,
    legal_engaged_user boolean DEFAULT false,
    legal_engaged_ai boolean DEFAULT false,
    legal_engaged_source text,
    security_review_user boolean DEFAULT false,
    security_review_ai boolean DEFAULT false,
    security_review_source text,
    scope_approved_user boolean DEFAULT false,
    scope_approved_ai boolean DEFAULT false,
    scope_approved_source text,
    discount_pending_user boolean DEFAULT false,
    discount_pending_ai boolean DEFAULT false,
    close_date_ai_confirmed boolean DEFAULT false,
    close_date_ai_source text,
    close_date_ai_confidence numeric(3,2),
    buyer_event_ai_confirmed boolean DEFAULT false,
    buyer_event_ai_source text,
    competitive_deal_ai boolean DEFAULT false,
    competitive_deal_user boolean DEFAULT false,
    competitive_competitors jsonb,
    price_sensitivity_ai boolean DEFAULT false,
    price_sensitivity_user boolean DEFAULT false,
    price_sensitivity_source text,
    health_score integer DEFAULT 100,
    health_score_breakdown jsonb,
    health_score_updated_at timestamp without time zone,
    org_id integer NOT NULL,
    playbook_id integer,
    signal_overrides jsonb DEFAULT '{}'::jsonb,
    stage_type character varying(50),
    stage_changed_at timestamp with time zone,
    handover_playbook_id integer,
    external_refs jsonb DEFAULT '{}'::jsonb NOT NULL
);


--
-- Name: deals_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.deals_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: deals_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.deals_id_seq OWNED BY public.deals.id;


--
-- Name: discovered_models; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.discovered_models (
    id bigint NOT NULL,
    provider text NOT NULL,
    model_id text NOT NULL,
    raw jsonb,
    first_seen_at timestamp with time zone DEFAULT now() NOT NULL,
    last_seen_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: discovered_models_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.discovered_models_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: discovered_models_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.discovered_models_id_seq OWNED BY public.discovered_models.id;


--
-- Name: domain_health_daily; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.domain_health_daily (
    id bigint NOT NULL,
    org_id integer NOT NULL,
    domain character varying(255) NOT NULL,
    metric_date date NOT NULL,
    source character varying(30) DEFAULT 'postmaster_v2'::character varying NOT NULL,
    spam_rate numeric(7,5),
    compliance_status character varying(30),
    auth_pass_rate numeric(7,5),
    delivery_errors jsonb,
    raw jsonb,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE domain_health_daily; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.domain_health_daily IS 'Domain-level deliverability health. Created in Phase 2, populated in Phase 6 (Google Postmaster Tools v2 nightly pull; later DMARC rua). Insight-rule thresholds: spam_rate < 0.001 safe; >= 0.003 Gmail may reject. Sparse below ~200 Gmail-recipient sends/day (Google privacy suppression).';


--
-- Name: domain_health_daily_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.domain_health_daily_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: domain_health_daily_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.domain_health_daily_id_seq OWNED BY public.domain_health_daily.id;


--
-- Name: email_delivery_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.email_delivery_events (
    id bigint NOT NULL,
    org_id integer NOT NULL,
    detected_at timestamp with time zone DEFAULT now() NOT NULL,
    provider character varying(20),
    ndr_external_id character varying(255),
    ndr_from character varying(255),
    failed_recipient character varying(255) NOT NULL,
    event_type character varying(20) NOT NULL,
    smtp_code character varying(20),
    diagnostic_excerpt text,
    prospect_id integer,
    step_log_id bigint,
    sender_account_id integer,
    campaign_id integer,
    enrollment_stopped boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_ede_event_type CHECK (((event_type)::text = ANY ((ARRAY['hard_bounce'::character varying, 'soft_bounce'::character varying, 'block'::character varying])::text[])))
);


--
-- Name: TABLE email_delivery_events; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.email_delivery_events IS 'Per-message bounce/block events parsed from NDR messages at inbox-sync Gate 1 by BounceDetectionService. The only per-message delivery signal available when sending via real Gmail/Outlook mailboxes. Feeds prospecting_metric_daily bounce measures and the OutboundInsightEngine deliverability causes. See docs/INSIGHTS_WBR_DESIGN.md Phase 2.';


--
-- Name: COLUMN email_delivery_events.event_type; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.email_delivery_events.event_type IS 'hard_bounce = permanent (5.1.x, user unknown) → list-quality cause, may auto-stop enrollment. soft_bounce = transient (4.x.x, mailbox full). block = policy/reputation rejection (5.7.x, spam/blocked) → sender-health cause.';


--
-- Name: email_delivery_events_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.email_delivery_events_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: email_delivery_events_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.email_delivery_events_id_seq OWNED BY public.email_delivery_events.id;


--
-- Name: email_engagement_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.email_engagement_events (
    id bigint NOT NULL,
    org_id integer NOT NULL,
    step_log_id bigint NOT NULL,
    prospect_id integer,
    event_type character varying(10) NOT NULL,
    url text,
    link_index integer,
    user_agent text,
    ip character varying(64),
    is_bot boolean DEFAULT false NOT NULL,
    bot_reason character varying(40),
    occurred_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_eee_type CHECK (((event_type)::text = ANY ((ARRAY['open'::character varying, 'click'::character varying])::text[])))
);


--
-- Name: TABLE email_engagement_events; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.email_engagement_events IS 'Raw open/click events from the public tracking endpoints. Bot-classified events are flagged, never dropped (D41). Snapshot measures count is_bot=false only. Opens are DIRECTIONAL (Apple MPP auto-fires pixels, Gmail proxies images) — labeled as such in the WBR grid.';


--
-- Name: email_engagement_events_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.email_engagement_events_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: email_engagement_events_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.email_engagement_events_id_seq OWNED BY public.email_engagement_events.id;


--
-- Name: email_filter_log; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.email_filter_log (
    id integer NOT NULL,
    org_id integer NOT NULL,
    user_id integer NOT NULL,
    sync_date timestamp with time zone DEFAULT now() NOT NULL,
    from_address character varying(255),
    to_address character varying(255),
    subject character varying(500),
    reason character varying(50),
    provider character varying(20),
    external_id character varying(255)
);


--
-- Name: email_filter_log_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.email_filter_log_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: email_filter_log_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.email_filter_log_id_seq OWNED BY public.email_filter_log.id;


--
-- Name: email_sync_history; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.email_sync_history (
    id integer NOT NULL,
    user_id integer NOT NULL,
    sync_type character varying(50) DEFAULT 'email'::character varying,
    status character varying(50),
    items_processed integer DEFAULT 0,
    items_failed integer DEFAULT 0,
    last_sync_date timestamp without time zone,
    error_message text,
    created_at timestamp without time zone DEFAULT now(),
    org_id integer NOT NULL
);


--
-- Name: TABLE email_sync_history; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.email_sync_history IS 'Tracks email synchronization history and status';


--
-- Name: email_sync_history_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.email_sync_history_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: email_sync_history_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.email_sync_history_id_seq OWNED BY public.email_sync_history.id;


--
-- Name: email_threads; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.email_threads (
    id integer NOT NULL,
    org_id integer NOT NULL,
    conversation_id character varying(500) NOT NULL,
    handover_id integer NOT NULL,
    subject text,
    tagged_by integer,
    tagged_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE email_threads; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.email_threads IS 'Maps an email conversation to a project. One conversation, one project — so a message cannot be inherited into two. Messages arriving later on a mapped conversation are stamped at ingest with tag_source = ''thread''. Tagging a conversation does not move mail; it publishes every mailbox copy to the project team.';


--
-- Name: COLUMN email_threads.subject; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.email_threads.subject IS 'Subject at the time of tagging, kept so the project can list its threads without joining to a message that may since have been deleted from a mailbox.';


--
-- Name: email_threads_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.email_threads_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: email_threads_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.email_threads_id_seq OWNED BY public.email_threads.id;


--
-- Name: emails; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.emails (
    id integer NOT NULL,
    user_id integer,
    deal_id integer,
    contact_id integer,
    direction character varying(10) NOT NULL,
    subject character varying(500),
    body text,
    to_address character varying(255),
    from_address character varying(255),
    cc_addresses text,
    sent_at timestamp without time zone,
    opened_at timestamp without time zone,
    clicked_at timestamp without time zone,
    replied_at timestamp without time zone,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    deleted_at timestamp without time zone,
    external_id character varying(255),
    external_data jsonb,
    org_id integer NOT NULL,
    conversation_id character varying(500),
    tagged_by integer,
    tagged_at timestamp with time zone,
    tag_source text,
    prospect_id integer,
    provider character varying(20) DEFAULT 'outlook'::character varying,
    sender_account_id integer,
    body_quotable text,
    body_format text,
    handover_id integer,
    hidden_at timestamp with time zone,
    hidden_by integer,
    CONSTRAINT emails_body_format_check CHECK (((body_format IS NULL) OR (body_format = ANY (ARRAY['html'::text, 'plain'::text])))),
    CONSTRAINT emails_hidden_shape_chk CHECK ((((hidden_at IS NULL) AND (hidden_by IS NULL)) OR ((hidden_at IS NOT NULL) AND (hidden_by IS NOT NULL)))),
    CONSTRAINT emails_tag_source_check CHECK (((tag_source IS NULL) OR (tag_source = ANY (ARRAY['auto'::text, 'manual'::text, 'thread'::text]))))
);


--
-- Name: COLUMN emails.external_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.emails.external_id IS 'Outlook message ID for deduplication';


--
-- Name: COLUMN emails.external_data; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.emails.external_data IS 'Additional Outlook metadata (conversationId, importance, etc.)';


--
-- Name: COLUMN emails.body_quotable; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.emails.body_quotable IS 'The outbound HTML body as it stood immediately before EmailTrackingService decoration — signature included, tracking pixel and rewritten links absent. Source for the quoted-history block on threaded replies. Never send this directly; it is quote material only. NULL for rows written before 2026_75 and for inbound mail.';


--
-- Name: COLUMN emails.body_format; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.emails.body_format IS 'Format of body and body_quotable on this row. NULL = pre-2026_76, treat as html. Read by the threaded-reply quote builder: when the parent''s format differs from the current send format the quote block is skipped rather than emitted as broken markup.';


--
-- Name: COLUMN emails.handover_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.emails.handover_id IS 'The one project this message belongs to. Effective value, whether tagged directly or inherited from its conversation — see tag_source.';


--
-- Name: COLUMN emails.hidden_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.emails.hidden_at IS 'Suppressed from the project view. Distinct from untagging: the link and its provenance are kept, so it is reversible and auditable.';


--
-- Name: emails_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.emails_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: emails_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.emails_id_seq OWNED BY public.emails.id;


--
-- Name: enrichment_credit_log; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.enrichment_credit_log (
    id integer NOT NULL,
    org_id integer NOT NULL,
    provider character varying(40) NOT NULL,
    purpose character varying(20) DEFAULT 'enrichment'::character varying NOT NULL,
    operation character varying(60) NOT NULL,
    credits_used integer DEFAULT 1 NOT NULL,
    prospect_id integer,
    account_id integer,
    status character varying(20) DEFAULT 'ok'::character varying NOT NULL,
    metadata jsonb,
    occurred_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: enrichment_credit_log_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.enrichment_credit_log_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: enrichment_credit_log_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.enrichment_credit_log_id_seq OWNED BY public.enrichment_credit_log.id;


--
-- Name: entity_custom_fields; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.entity_custom_fields (
    id integer NOT NULL,
    org_id integer NOT NULL,
    entity_type character varying(20) NOT NULL,
    entity_id integer NOT NULL,
    field_key character varying(100) NOT NULL,
    field_label character varying(200),
    field_type character varying(20) DEFAULT 'text'::character varying NOT NULL,
    value_text text,
    value_number numeric,
    value_date date,
    value_bool boolean,
    source character varying(50) DEFAULT 'manual'::character varying,
    crm_field_key character varying(200),
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    campaign_id integer,
    field_def_id integer,
    CONSTRAINT entity_custom_fields_entity_type_check CHECK (((entity_type)::text = ANY ((ARRAY['deal'::character varying, 'contact'::character varying, 'account'::character varying, 'prospect'::character varying])::text[]))),
    CONSTRAINT entity_custom_fields_field_type_check CHECK (((field_type)::text = ANY ((ARRAY['text'::character varying, 'number'::character varying, 'date'::character varying, 'boolean'::character varying, 'picklist'::character varying])::text[])))
);


--
-- Name: COLUMN entity_custom_fields.source; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.entity_custom_fields.source IS 'Origin of the value: manual | csv | ai_research | crm_sync.';


--
-- Name: COLUMN entity_custom_fields.campaign_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.entity_custom_fields.campaign_id IS 'NULL = durable value on the entity; SET = campaign-scoped value (promote = write the NULL twin).';


--
-- Name: COLUMN entity_custom_fields.field_def_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.entity_custom_fields.field_def_id IS 'FK to custom_field_defs. Nullable: legacy/CRM rows predate defs; Phase F backfills.';


--
-- Name: entity_custom_fields_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.entity_custom_fields_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: entity_custom_fields_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.entity_custom_fields_id_seq OWNED BY public.entity_custom_fields.id;


--
-- Name: entity_signals; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.entity_signals (
    id integer NOT NULL,
    org_id integer NOT NULL,
    entity_type character varying(20) NOT NULL,
    entity_id integer NOT NULL,
    key character varying(100) NOT NULL,
    signal_def_id integer,
    value jsonb,
    source character varying(30) NOT NULL,
    observed_at timestamp with time zone DEFAULT now() NOT NULL,
    confidence character varying(10) DEFAULT 'medium'::character varying NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT entity_signals_confidence_check CHECK (((confidence)::text = ANY ((ARRAY['high'::character varying, 'medium'::character varying, 'low'::character varying])::text[]))),
    CONSTRAINT entity_signals_entity_type_check CHECK (((entity_type)::text = ANY ((ARRAY['account'::character varying, 'prospect'::character varying])::text[])))
);


--
-- Name: entity_signals_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.entity_signals_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: entity_signals_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.entity_signals_id_seq OWNED BY public.entity_signals.id;


--
-- Name: etl_row_log; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.etl_row_log (
    batch text NOT NULL,
    table_name text NOT NULL,
    row_id bigint NOT NULL,
    created_at timestamp with time zone DEFAULT now()
);


--
-- Name: project_play_instances; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.project_play_instances (
    id integer NOT NULL,
    handover_id integer NOT NULL,
    org_id integer NOT NULL,
    play_id integer,
    stage_key text NOT NULL,
    title text NOT NULL,
    description text,
    channel text,
    priority text DEFAULT 'medium'::text,
    execution_type text DEFAULT 'parallel'::text NOT NULL,
    is_gate boolean DEFAULT false NOT NULL,
    due_date date,
    sort_order integer DEFAULT 0 NOT NULL,
    status text DEFAULT 'not_started'::text NOT NULL,
    is_manual boolean DEFAULT false NOT NULL,
    overridden_by integer,
    completed_at timestamp with time zone,
    completed_by integer,
    action_id integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    playbook_id integer,
    due_anchor character varying(20) DEFAULT 'created'::character varying NOT NULL,
    completion_note text,
    completion_evidence jsonb,
    owner_user_id integer,
    parent_instance_id integer,
    baseline_due_date date,
    baseline_source text,
    depends_on integer[],
    review_target_status text,
    review_submitted_at timestamp with time zone,
    review_submitted_by integer,
    review_evidence jsonb,
    fired_action_ids integer[],
    added_by_move_request_id integer,
    scope_added_at timestamp with time zone,
    CONSTRAINT project_play_instances_baseline_source_chk CHECK (((baseline_source IS NULL) OR (baseline_source = ANY (ARRAY['original'::text, 'inferred'::text, 'rebaselined'::text])))),
    CONSTRAINT project_play_instances_depends_not_self CHECK (((depends_on IS NULL) OR (NOT (id = ANY (depends_on))))),
    CONSTRAINT project_play_instances_due_anchor_check CHECK (((due_anchor)::text = ANY (ARRAY['created'::text, 'go_live'::text, 'project_start'::text]))),
    CONSTRAINT project_play_instances_parent_not_self CHECK (((parent_instance_id IS NULL) OR (parent_instance_id <> id))),
    CONSTRAINT project_play_instances_review_complete_chk CHECK (((status <> 'in_review'::text) OR (review_target_status IS NOT NULL))),
    CONSTRAINT project_play_instances_review_target_chk CHECK (((review_target_status IS NULL) OR (review_target_status = ANY (ARRAY['completed'::text, 'skipped'::text, 'cancelled'::text])))),
    CONSTRAINT project_play_instances_status_check CHECK ((status = ANY (ARRAY['not_started'::text, 'in_progress'::text, 'blocked'::text, 'snoozed'::text, 'in_review'::text, 'completed'::text, 'skipped'::text, 'cancelled'::text])))
);


--
-- Name: COLUMN project_play_instances.due_anchor; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.project_play_instances.due_anchor IS 'created = offset from row insertion (legacy; the source of phantom overdue on unstarted projects). go_live = signed offset from the project go-live date. project_start = offset from started_at, resolved when the project leaves draft.';


--
-- Name: COLUMN project_play_instances.depends_on; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.project_play_instances.depends_on IS 'Sibling project_play_instances.id values that must be completed or skipped before this task may start. INSTANCE ids — not the play ids in playbook_plays.depends_on. NULL/empty means no prerequisites.';


--
-- Name: COLUMN project_play_instances.review_target_status; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.project_play_instances.review_target_status IS 'What the submitter is asking for: completed | skipped | cancelled. NULL unless status = ''in_review''. As of 2026_130.';


--
-- Name: COLUMN project_play_instances.review_evidence; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.project_play_instances.review_evidence IS 'Evidence captured at submission ({snippet, ...}). Carried into completion_evidence on approval so approval does not re-demand it.';


--
-- Name: COLUMN project_play_instances.fired_action_ids; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.project_play_instances.fired_action_ids IS 'actions.id rows created as a CONSEQUENCE of this play completing (next-play chain + dependents unblocked). Cancelled when a completion is rejected, un-cancelled if it is later re-approved.';


--
-- Name: COLUMN project_play_instances.scope_added_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.project_play_instances.scope_added_at IS 'When this task was added to an already-frozen plan by an approved daily work move request. NULL for everything in the original or provisional plan. Independent of baseline_source, which a rebaseline overwrites. As of 2026_142.';


--
-- Name: sales_handover_commitments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sales_handover_commitments (
    id integer NOT NULL,
    handover_id integer NOT NULL,
    org_id integer NOT NULL,
    description text NOT NULL,
    commitment_type character varying(20) DEFAULT 'promise'::character varying NOT NULL,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    due_date date,
    owner_user_id integer,
    status character varying(20) DEFAULT 'open'::character varying NOT NULL,
    closed_at timestamp with time zone,
    closed_by integer,
    closure_note text,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT sales_handover_commitments_closed_at_check CHECK (((((status)::text = ANY ((ARRAY['met'::character varying, 'waived'::character varying, 'breached'::character varying])::text[])) AND (closed_at IS NOT NULL)) OR (((status)::text = ANY ((ARRAY['open'::character varying, 'in_progress'::character varying])::text[])) AND (closed_at IS NULL)))),
    CONSTRAINT sales_handover_commitments_closure_note_check CHECK ((((status)::text <> ALL ((ARRAY['waived'::character varying, 'breached'::character varying])::text[])) OR ((closure_note IS NOT NULL) AND (length(btrim(closure_note)) > 0)))),
    CONSTRAINT sales_handover_commitments_commitment_type_check CHECK (((commitment_type)::text = ANY ((ARRAY['promise'::character varying, 'risk'::character varying, 'red_flag'::character varying])::text[]))),
    CONSTRAINT sales_handover_commitments_status_check CHECK (((status)::text = ANY ((ARRAY['open'::character varying, 'in_progress'::character varying, 'met'::character varying, 'waived'::character varying, 'breached'::character varying])::text[])))
);


--
-- Name: TABLE sales_handover_commitments; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.sales_handover_commitments IS 'Promises made to the customer, known risks, and red flags captured by sales before submitting the handover. Visible to service team.';


--
-- Name: COLUMN sales_handover_commitments.due_date; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sales_handover_commitments.due_date IS 'Date the commitment was promised for. Drives HandoverRulesEngine.handover_commitment_overdue. NULL = no date agreed (allowed; the rule simply skips it).';


--
-- Name: COLUMN sales_handover_commitments.owner_user_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sales_handover_commitments.owner_user_id IS 'Who owes this. Usually the assigned_service_owner post-acknowledgement, but a commitment can be owned by the sales rep (e.g. a pricing concession they must formalise).';


--
-- Name: COLUMN sales_handover_commitments.status; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sales_handover_commitments.status IS 'open | in_progress | met | waived | breached. The last three are terminal. waived = customer released us from it; breached = we did not deliver. Both require closure_note.';


--
-- Name: sales_handovers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sales_handovers (
    id integer NOT NULL,
    org_id integer NOT NULL,
    deal_id integer,
    account_id integer,
    assigned_service_owner_id integer,
    status character varying(30) DEFAULT 'draft'::character varying NOT NULL,
    go_live_date date,
    contract_value numeric(15,2),
    commercial_terms_summary text,
    playbook_id integer,
    created_by integer NOT NULL,
    submitted_at timestamp with time zone,
    acknowledged_at timestamp with time zone,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    completed_at timestamp with time zone,
    completed_by integer,
    cancelled_at timestamp with time zone,
    cancelled_by integer,
    closure_summary text,
    contact_add_policy jsonb DEFAULT '{"admins": true, "deal_owner": true, "named_users": [], "service_owner": true}'::jsonb NOT NULL,
    name text,
    project_kind text DEFAULT 'customer'::text NOT NULL,
    budget numeric(15,2),
    manager_label text,
    playbook_changed_at timestamp with time zone,
    playbook_changed_by integer,
    previous_playbook_id integer,
    signed_off_by integer,
    signed_off_at timestamp with time zone,
    signoff_note text,
    media_capture_mode text DEFAULT 'always'::text NOT NULL,
    started_at timestamp with time zone,
    baseline_frozen_at timestamp with time zone,
    evidence_config jsonb,
    tracking_mode text DEFAULT 'timeboxed'::text NOT NULL,
    retired_at timestamp with time zone,
    retired_by integer,
    CONSTRAINT chk_sh_retired_shape CHECK ((((retired_at IS NULL) AND (retired_by IS NULL)) OR ((retired_at IS NOT NULL) AND (retired_by IS NOT NULL) AND (tracking_mode = 'standing'::text)))),
    CONSTRAINT chk_sh_standing_never_completes CHECK (((tracking_mode = 'timeboxed'::text) OR (((status)::text <> 'completed'::text) AND (completed_at IS NULL)))),
    CONSTRAINT chk_sh_standing_no_go_live CHECK (((go_live_date IS NULL) OR (tracking_mode = 'timeboxed'::text))),
    CONSTRAINT sales_handovers_budget_internal_chk CHECK (((budget IS NULL) OR (project_kind = 'internal'::text))),
    CONSTRAINT sales_handovers_kind_shape_chk CHECK ((((project_kind = 'internal'::text) AND (account_id IS NULL) AND (deal_id IS NULL)) OR ((project_kind = 'customer'::text) AND ((account_id IS NOT NULL) OR (deal_id IS NOT NULL))))),
    CONSTRAINT sales_handovers_manager_label_chk CHECK (((manager_label IS NULL) OR (btrim(manager_label) <> ''::text))),
    CONSTRAINT sales_handovers_media_capture_mode_chk CHECK ((media_capture_mode = ANY (ARRAY['ask'::text, 'always'::text, 'never'::text]))),
    CONSTRAINT sales_handovers_name_required_chk CHECK (((deal_id IS NOT NULL) OR ((name IS NOT NULL) AND (btrim(name) <> ''::text)))),
    CONSTRAINT sales_handovers_project_kind_chk CHECK ((project_kind = ANY (ARRAY['customer'::text, 'internal'::text]))),
    CONSTRAINT sales_handovers_signoff_shape_chk CHECK ((((signed_off_at IS NULL) AND (signed_off_by IS NULL)) OR ((signed_off_at IS NOT NULL) AND (signed_off_by IS NOT NULL)))),
    CONSTRAINT sales_handovers_status_check CHECK (((status)::text = ANY ((ARRAY['draft'::character varying, 'submitted'::character varying, 'acknowledged'::character varying, 'in_progress'::character varying, 'completed'::character varying, 'cancelled'::character varying])::text[]))),
    CONSTRAINT sales_handovers_tracking_mode_chk CHECK ((tracking_mode = ANY (ARRAY['timeboxed'::text, 'standing'::text])))
);


--
-- Name: TABLE sales_handovers; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.sales_handovers IS 'One record per closed_won deal. Created automatically when a deal enters the closed_won stage. Sales fills it; service acknowledges and works it.';


--
-- Name: COLUMN sales_handovers.playbook_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sales_handovers.playbook_id IS 'The handover_s2i playbook active at time of creation. Play instances are linked via sales_handover_plays. Nullable — handover works without it.';


--
-- Name: COLUMN sales_handovers.closure_summary; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sales_handovers.closure_summary IS 'Free-text wrap-up captured at completion or cancellation. Required for cancelled (enforced in service layer, not DB, so an admin backfill is not blocked).';


--
-- Name: COLUMN sales_handovers.name; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sales_handovers.name IS 'Project name. Required when there is no deal; otherwise falls back to deals.name.';


--
-- Name: COLUMN sales_handovers.project_kind; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sales_handovers.project_kind IS 'customer = delivery for an account. internal = run inside the org, no account, no deal.';


--
-- Name: COLUMN sales_handovers.budget; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sales_handovers.budget IS 'Planned spend, internal projects only. Not revenue — see contract_value.';


--
-- Name: COLUMN sales_handovers.manager_label; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sales_handovers.manager_label IS 'Per-project override for what the accountable person is called. NULL = use the org default.';


--
-- Name: COLUMN sales_handovers.previous_playbook_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sales_handovers.previous_playbook_id IS 'The playbook replaced by the most recent swap. Its plays are cancelled, not deleted.';


--
-- Name: COLUMN sales_handovers.signed_off_by; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sales_handovers.signed_off_by IS 'The internal customer who accepted the project as done. Distinct from completed_by, which is whoever moved the record to completed. Whether sign-off BLOCKS completion is per-org config: settings->project_access->closure_signoff_mode (soft|hard).';


--
-- Name: COLUMN sales_handovers.media_capture_mode; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sales_handovers.media_capture_mode IS 'always (default) = capture on arrival, no prompt; the team can still Remove. ask = capture, then prompt to Keep/Remove. never = do not capture; the message is marked skipped and stays visible so nothing is lost quietly. Capture is automatic by default because a Cloud API number has no app inbox — an attachment GoWarm does not fetch is unreachable by anyone.';


--
-- Name: COLUMN sales_handovers.started_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sales_handovers.started_at IS 'When the project left draft. Anchor date for due_anchor = project_start.';


--
-- Name: COLUMN sales_handovers.baseline_frozen_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sales_handovers.baseline_frozen_at IS 'When the plan stopped being provisional. NULL = still in draft, due date edits move baseline_due_date silently. Set = every later date change is a tracked rebaseline.';


--
-- Name: COLUMN sales_handovers.evidence_config; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sales_handovers.evidence_config IS 'Per-project override of the org default in organizations.settings.evidence. Keys: required (bool), requiredForGates (bool). NULL = inherit the org setting.';


--
-- Name: COLUMN sales_handovers.tracking_mode; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sales_handovers.tracking_mode IS 'Does this project ever finish? timeboxed = owner and end date, completes once, counts in the project statistics. standing = no end date, never completes, can only be retired, excluded from the active count. ORTHOGONAL to project_kind: a retainer is customer+standing and a migration is internal+timeboxed. Never fold the two into one column.';


--
-- Name: COLUMN sales_handovers.retired_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sales_handovers.retired_at IS 'Retirement, the standing-initiative equivalent of completion. Deliberately a timestamp and NOT a seventh sales_handovers.status value: a new status word would have to be taught to two transition tables, the statusMeta map, the status filter and the status index, and every one that missed it would fail silently. Retiring a timeboxed project is refused by chk_sh_retired_shape.';


--
-- Name: COLUMN sales_handovers.retired_by; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sales_handovers.retired_by IS 'Who retired it. Moves with retired_at — never set one alone.';


--
-- Name: handover_deliverable_rollup; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.handover_deliverable_rollup AS
 SELECT h.id AS handover_id,
    h.org_id,
    h.status,
    h.go_live_date,
    (h.go_live_date - CURRENT_DATE) AS days_to_go_live,
    count(DISTINCT ppi.id) AS plays_total,
    count(DISTINCT ppi.id) FILTER (WHERE (ppi.status = ANY (ARRAY['completed'::text, 'skipped'::text, 'cancelled'::text]))) AS plays_done,
    count(DISTINCT ppi.id) FILTER (WHERE ((ppi.status <> ALL (ARRAY['completed'::text, 'skipped'::text, 'cancelled'::text, 'snoozed'::text])) AND (ppi.due_date < CURRENT_DATE))) AS plays_overdue,
    count(DISTINCT ppi.id) FILTER (WHERE (ppi.is_gate AND (ppi.status <> ALL (ARRAY['completed'::text, 'skipped'::text, 'cancelled'::text])))) AS gates_open,
    count(DISTINCT c.id) AS commitments_total,
    count(DISTINCT c.id) FILTER (WHERE ((c.status)::text = ANY (ARRAY[('met'::character varying)::text, ('waived'::character varying)::text, ('breached'::character varying)::text]))) AS commitments_closed,
    count(DISTINCT c.id) FILTER (WHERE (((c.status)::text = ANY (ARRAY[('open'::character varying)::text, ('in_progress'::character varying)::text])) AND (c.due_date < CURRENT_DATE))) AS commitments_overdue,
    count(DISTINCT c.id) FILTER (WHERE ((c.status)::text = 'breached'::text)) AS commitments_breached,
    ((count(DISTINCT ppi.id) FILTER (WHERE (ppi.is_gate AND (ppi.status <> ALL (ARRAY['completed'::text, 'skipped'::text, 'cancelled'::text])))) = 0) AND (count(DISTINCT c.id) FILTER (WHERE ((c.status)::text = ANY (ARRAY[('open'::character varying)::text, ('in_progress'::character varying)::text]))) = 0)) AS is_closeable
   FROM ((public.sales_handovers h
     LEFT JOIN public.project_play_instances ppi ON ((ppi.handover_id = h.id)))
     LEFT JOIN public.sales_handover_commitments c ON ((c.handover_id = h.id)))
  GROUP BY h.id, h.org_id, h.status, h.go_live_date;


--
-- Name: VIEW handover_deliverable_rollup; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON VIEW public.handover_deliverable_rollup IS 'Per-handover deliverable aggregate: play + commitment counts, overdue counts, and is_closeable. Read by handover.service.list(), canClose(), handoverHealthService and notificationService. Reads project_play_instances as of 2026_112 (was deal_play_instances via sales_handover_plays, which froze after the 2026_109 split).';


--
-- Name: holiday_calendar_dates; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.holiday_calendar_dates (
    id integer NOT NULL,
    org_id integer NOT NULL,
    calendar_id integer NOT NULL,
    holiday_date date NOT NULL,
    label text,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: holiday_calendar_dates_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.holiday_calendar_dates_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: holiday_calendar_dates_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.holiday_calendar_dates_id_seq OWNED BY public.holiday_calendar_dates.id;


--
-- Name: holiday_calendars; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.holiday_calendars (
    id integer NOT NULL,
    org_id integer NOT NULL,
    name text NOT NULL,
    is_default boolean DEFAULT false NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: holiday_calendars_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.holiday_calendars_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: holiday_calendars_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.holiday_calendars_id_seq OWNED BY public.holiday_calendars.id;


--
-- Name: linkedin_connections; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.linkedin_connections (
    id bigint NOT NULL,
    org_id integer NOT NULL,
    owner_id integer NOT NULL,
    identity_key text NOT NULL,
    member_urn text,
    linkedin_url text,
    full_name text NOT NULL,
    first_name text,
    last_name text,
    company_name text,
    company_domain text,
    title text,
    connected_on date,
    status text DEFAULT 'active'::text NOT NULL,
    first_seen_at timestamp with time zone DEFAULT now() NOT NULL,
    last_seen_in_snapshot_at timestamp with time zone,
    missing_since timestamp with time zone,
    prospect_id integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_linkedin_connections_status CHECK ((status = ANY (ARRAY['active'::text, 'pending_disconnect'::text, 'disconnected'::text])))
);


--
-- Name: TABLE linkedin_connections; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.linkedin_connections IS 'Full 1st-degree LinkedIn network roster per (org, owner). Separate from prospects; promote-on-signal. identity_key (app-computed, URN→slug→name+connected_on) is the per-(org,owner) uniqueness anchor.';


--
-- Name: COLUMN linkedin_connections.identity_key; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.linkedin_connections.identity_key IS 'App-computed identity: urn:<urn> | slug:<lowerslug> | nd:<lowername>|<connected_on>. Single uniqueness guarantee per (org_id, owner_id). Upgraded URN-first via controlled merge in P2, never a blind UPDATE.';


--
-- Name: COLUMN linkedin_connections.connected_on; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.linkedin_connections.connected_on IS 'LinkedIn "Connected On" date. Immutable across exports — survives a company change, so it anchors move detection in the CSV bridge key.';


--
-- Name: COLUMN linkedin_connections.prospect_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.linkedin_connections.prospect_id IS 'Set (P1+) when a qualifying job-change promotes this connection into a prospect. NULL means network-only.';


--
-- Name: linkedin_connections_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.linkedin_connections_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: linkedin_connections_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.linkedin_connections_id_seq OWNED BY public.linkedin_connections.id;


--
-- Name: linkedin_message_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.linkedin_message_events (
    id bigint NOT NULL,
    org_id integer NOT NULL,
    prospect_id integer NOT NULL,
    user_id integer NOT NULL,
    seat text NOT NULL,
    message_urn text NOT NULL,
    thread_urn text,
    direction text NOT NULL,
    counted boolean DEFAULT false NOT NULL,
    occurred_at timestamp with time zone NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT linkedin_message_events_direction_check CHECK ((direction = ANY (ARRAY['outbound'::text, 'inbound'::text])))
);


--
-- Name: TABLE linkedin_message_events; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.linkedin_message_events IS 'Dedup ledger for LinkedIn inbox harvest. message_urn is LinkedIn''s stable backendUrn; counters on prospects bump only when a row inserts AND counted=true (post-acceptance gate, design doc §5.3/F14).';


--
-- Name: linkedin_message_events_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.linkedin_message_events_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: linkedin_message_events_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.linkedin_message_events_id_seq OWNED BY public.linkedin_message_events.id;


--
-- Name: linkedin_profiles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.linkedin_profiles (
    id integer NOT NULL,
    org_id integer NOT NULL,
    linkedin_slug character varying(255) NOT NULL,
    linkedin_url character varying(500) NOT NULL,
    full_name character varying(255),
    headline text,
    location character varying(255),
    about text,
    experience jsonb DEFAULT '[]'::jsonb NOT NULL,
    education jsonb DEFAULT '[]'::jsonb NOT NULL,
    activity jsonb DEFAULT '[]'::jsonb NOT NULL,
    source character varying(50) DEFAULT 'extension'::character varying NOT NULL,
    enrichment_meta jsonb DEFAULT '{}'::jsonb NOT NULL,
    last_captured_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    last_basics_captured_at timestamp without time zone,
    last_about_captured_at timestamp without time zone,
    last_exp_captured_at timestamp without time zone,
    last_edu_captured_at timestamp without time zone,
    last_activity_captured_at timestamp without time zone,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    deleted_at timestamp without time zone,
    capture_meta jsonb DEFAULT '{}'::jsonb NOT NULL
);


--
-- Name: linkedin_profiles_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.linkedin_profiles_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: linkedin_profiles_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.linkedin_profiles_id_seq OWNED BY public.linkedin_profiles.id;


--
-- Name: list_signal_mappings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.list_signal_mappings (
    id integer NOT NULL,
    org_id integer NOT NULL,
    name character varying(255) NOT NULL,
    source_kind character varying(30) DEFAULT 'csv'::character varying NOT NULL,
    mappings jsonb DEFAULT '[]'::jsonb NOT NULL,
    created_by integer,
    active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE list_signal_mappings; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.list_signal_mappings IS 'Reusable column→signal mapping templates for Motion-1 list ingest (P6). mappings is a jsonb array of {column, signal_key, entity, value_type, confidence?}. Org-shared (D10); created_by ⇒ rep-added. Shape-only validated.';


--
-- Name: list_signal_mappings_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.list_signal_mappings_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: list_signal_mappings_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.list_signal_mappings_id_seq OWNED BY public.list_signal_mappings.id;


--
-- Name: meeting_attendees; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.meeting_attendees (
    meeting_id integer NOT NULL,
    contact_id integer NOT NULL,
    attendance_status character varying(50) DEFAULT 'invited'::character varying,
    source character varying(20) DEFAULT 'calendar'::character varying NOT NULL,
    org_id integer,
    prospect_id integer,
    CONSTRAINT chk_meeting_attendees_has_person CHECK (((contact_id IS NOT NULL) OR (prospect_id IS NOT NULL))),
    CONSTRAINT chk_meeting_attendees_source CHECK (((source)::text = ANY ((ARRAY['calendar'::character varying, 'transcript'::character varying, 'manual'::character varying])::text[]))),
    CONSTRAINT chk_meeting_attendees_status CHECK (((attendance_status)::text = ANY ((ARRAY['invited'::character varying, 'attended'::character varying, 'no_show'::character varying, 'unknown'::character varying])::text[])))
);


--
-- Name: meeting_transcripts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.meeting_transcripts (
    id integer NOT NULL,
    user_id integer NOT NULL,
    meeting_id integer,
    deal_id integer,
    transcript_text text NOT NULL,
    source character varying(50) DEFAULT 'manual_upload'::character varying,
    analysis_status character varying(50) DEFAULT 'pending'::character varying,
    analysis_result jsonb,
    meeting_date timestamp without time zone,
    duration_minutes integer,
    attendees jsonb,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    org_id integer NOT NULL
);


--
-- Name: TABLE meeting_transcripts; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.meeting_transcripts IS 'Stores meeting transcripts and AI analysis results';


--
-- Name: COLUMN meeting_transcripts.source; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.meeting_transcripts.source IS 'Source of transcript: manual_upload, zoom, teams, google_meet';


--
-- Name: COLUMN meeting_transcripts.analysis_result; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.meeting_transcripts.analysis_result IS 'JSON containing AI-extracted insights, action items, concerns, commitments';


--
-- Name: meeting_transcripts_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.meeting_transcripts_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: meeting_transcripts_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.meeting_transcripts_id_seq OWNED BY public.meeting_transcripts.id;


--
-- Name: meetings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.meetings (
    id integer NOT NULL,
    deal_id integer,
    user_id integer,
    title character varying(255) NOT NULL,
    description text,
    meeting_type character varying(50),
    start_time timestamp without time zone NOT NULL,
    end_time timestamp without time zone NOT NULL,
    location character varying(255),
    status character varying(50) DEFAULT 'scheduled'::character varying,
    prep_doc text,
    notes text,
    recording_url character varying(500),
    transcript text,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    deleted_at timestamp without time zone,
    external_id character varying(500),
    source character varying(50) DEFAULT 'manual'::character varying,
    external_data jsonb,
    transcript_id integer,
    org_id integer NOT NULL,
    action_id integer,
    prospect_id integer,
    account_id integer,
    handover_id integer
);


--
-- Name: COLUMN meetings.external_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.meetings.external_id IS 'Outlook/Google Calendar event ID';


--
-- Name: COLUMN meetings.source; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.meetings.source IS 'Source of meeting: manual, outlook, google';


--
-- Name: COLUMN meetings.external_data; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.meetings.external_data IS 'Raw calendar provider data (JSON)';


--
-- Name: meetings_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.meetings_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: meetings_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.meetings_id_seq OWNED BY public.meetings.id;


--
-- Name: merged_contacts_archive; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merged_contacts_archive (
    id integer NOT NULL,
    original_id integer NOT NULL,
    merged_into_id integer NOT NULL,
    org_id integer NOT NULL,
    contact_data jsonb NOT NULL,
    merged_by integer,
    field_overrides jsonb DEFAULT '{}'::jsonb,
    merged_at timestamp with time zone DEFAULT now()
);


--
-- Name: merged_contacts_archive_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.merged_contacts_archive_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: merged_contacts_archive_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.merged_contacts_archive_id_seq OWNED BY public.merged_contacts_archive.id;


--
-- Name: module_access_requests; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.module_access_requests (
    id integer NOT NULL,
    org_id integer NOT NULL,
    user_id integer NOT NULL,
    requested_by integer,
    module_key text NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    reason text,
    review_reason text,
    reviewed_by integer,
    reviewed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT module_access_requests_status_chk CHECK ((status = ANY (ARRAY['pending'::text, 'approved'::text, 'rejected'::text])))
);


--
-- Name: module_access_requests_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.module_access_requests_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: module_access_requests_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.module_access_requests_id_seq OWNED BY public.module_access_requests.id;


--
-- Name: msteams_connections; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.msteams_connections (
    id integer NOT NULL,
    org_id integer NOT NULL,
    user_id integer NOT NULL,
    entra_tenant_id text,
    entra_object_id text,
    entra_upn text,
    display_name text,
    status text DEFAULT 'connected'::text NOT NULL,
    status_detail text,
    capture_enabled boolean DEFAULT true NOT NULL,
    last_discovery_at timestamp with time zone,
    last_discovery_error text,
    discovered_chat_count integer DEFAULT 0 NOT NULL,
    discovered_channel_count integer DEFAULT 0 NOT NULL,
    connected_at timestamp with time zone DEFAULT now() NOT NULL,
    disconnected_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT msteams_connections_status_chk CHECK ((status = ANY (ARRAY['connected'::text, 'consent_required'::text, 'token_expired'::text, 'revoked'::text, 'disconnected'::text])))
);


--
-- Name: TABLE msteams_connections; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.msteams_connections IS 'A rep who has connected Microsoft Teams via delegated OAuth. Read-only by design: no send-side columns. Access and refresh tokens live in oauth_tokens under provider ''teams''; this table holds Entra identity, discovery state and the capture switch.';


--
-- Name: COLUMN msteams_connections.entra_object_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_connections.entra_object_id IS 'The signed-in user''s Entra object id from /me. chatMessage.from.user.id carries the same value on every message, so this is how a sender resolves to a GoWarmCRM user without name matching. Nullable only between row creation and the first /me call.';


--
-- Name: COLUMN msteams_connections.status; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_connections.status IS 'connected = token refreshing normally. consent_required = a scope was added or withdrawn at the tenant and the user must re-approve. token_expired = refresh failed but not identifiably revoked; retryable. revoked = access withdrawn, needs fresh consent. disconnected = the user or an admin switched it off here.';


--
-- Name: COLUMN msteams_connections.capture_enabled; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_connections.capture_enabled IS 'Pauses capture without tearing down the connection. Deliberately separate from status so a freeze window does not cost a re-consent.';


--
-- Name: COLUMN msteams_connections.last_discovery_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_connections.last_discovery_at IS 'Teams membership changes silently — nothing notifies us that a rep joined a channel. Discovery is a poll, and the age of this column is how the UI knows the triage list may be incomplete.';


--
-- Name: msteams_connections_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.msteams_connections_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: msteams_connections_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.msteams_connections_id_seq OWNED BY public.msteams_connections.id;


--
-- Name: msteams_conversation_participants; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.msteams_conversation_participants (
    id integer NOT NULL,
    org_id integer NOT NULL,
    conversation_id integer NOT NULL,
    entra_object_id text NOT NULL,
    user_id integer,
    display_name text,
    email text,
    is_external boolean DEFAULT false NOT NULL,
    joined_at timestamp with time zone,
    left_at timestamp with time zone,
    first_seen_at timestamp with time zone DEFAULT now() NOT NULL,
    last_seen_at timestamp with time zone DEFAULT now() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE msteams_conversation_participants; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.msteams_conversation_participants IS 'Who is in each captured conversation, time-bounded. joined_at and left_at bound what a person may read: being added last week must not grant three months of history. is_external flags a guest or cross-tenant participant, who is recorded and rendered but never linked to a GoWarmCRM user.';


--
-- Name: msteams_conversation_participants_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.msteams_conversation_participants_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: msteams_conversation_participants_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.msteams_conversation_participants_id_seq OWNED BY public.msteams_conversation_participants.id;


--
-- Name: msteams_conversations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.msteams_conversations (
    id integer NOT NULL,
    org_id integer NOT NULL,
    connection_id integer NOT NULL,
    kind text NOT NULL,
    graph_id text NOT NULL,
    team_id text,
    topic text,
    display_name text,
    team_name text,
    member_count integer,
    web_url text,
    is_watched boolean DEFAULT false NOT NULL,
    binding_status text DEFAULT 'unbound'::text NOT NULL,
    watched_by integer,
    watched_at timestamp with time zone,
    bound_by integer,
    bound_at timestamp with time zone,
    first_seen_at timestamp with time zone DEFAULT now() NOT NULL,
    last_discovered_at timestamp with time zone DEFAULT now() NOT NULL,
    last_activity_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    capture_started_at timestamp with time zone,
    capture_stopped_at timestamp with time zone,
    message_count integer DEFAULT 0 NOT NULL,
    last_message_at timestamp with time zone,
    membership_type text,
    is_readable boolean,
    readability_checked_at timestamp with time zone,
    readability_error text,
    CONSTRAINT msteams_conversations_binding_chk CHECK ((binding_status = ANY (ARRAY['unbound'::text, 'bound'::text, 'bound_account'::text, 'bound_pool'::text, 'ignored'::text]))),
    CONSTRAINT msteams_conversations_decided_chk CHECK (((is_watched = true) OR (binding_status = ANY (ARRAY['unbound'::text, 'ignored'::text])))),
    CONSTRAINT msteams_conversations_kind_chk CHECK ((kind = ANY (ARRAY['oneOnOne'::text, 'group'::text, 'meeting'::text, 'channel'::text]))),
    CONSTRAINT msteams_conversations_membership_chk CHECK (((membership_type IS NULL) OR ((kind = 'channel'::text) AND (membership_type = ANY (ARRAY['standard'::text, 'private'::text, 'shared'::text, 'unknown'::text]))))),
    CONSTRAINT msteams_conversations_shape_chk CHECK ((((kind = 'channel'::text) AND (team_id IS NOT NULL)) OR ((kind <> 'channel'::text) AND (team_id IS NULL))))
);


--
-- Name: TABLE msteams_conversations; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.msteams_conversations IS 'Chats and channels a connected rep belongs to, as found by discovery. One row per (connection, conversation) — two reps in the same channel is two rows, because watching is a per-rep decision. Phase 0 WRITES this table and captures nothing; 2026_126 reads is_watched to decide what to subscribe to.';


--
-- Name: COLUMN msteams_conversations.kind; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_conversations.kind IS 'oneOnOne, group, meeting (auto-created per Teams call), or channel. Meeting chats dominate by volume — 405 of 475 in the measured pilot tenant — so triage hides them by default and capture ignores them unless somebody deliberately watches one. Graph''s chatType is an open enum; unrecognised values are mapped to ''group'' at ingest rather than failing the poll.';


--
-- Name: COLUMN msteams_conversations.graph_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_conversations.graph_id IS 'The chat id for a chat, or the channel id for a channel — as Graph returns it, never a local id. This is the value that goes into conversation_bindings.thread_ref.';


--
-- Name: COLUMN msteams_conversations.team_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_conversations.team_id IS 'The team owning a channel. NULL for chats. Required for channels because addressing one takes both ids: /teams/{team_id}/channels/{graph_id}/messages.';


--
-- Name: COLUMN msteams_conversations.binding_status; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_conversations.binding_status IS 'unbound = discovered, nobody has said how this is organised (shows in triage). bound = one project; messages inherit it. bound_account = organised around a vendor/partner. bound_pool = several declared projects. ignored = a human said this is not project traffic. Same vocabulary as whatsapp_session_groups so one triage component serves both channels.';


--
-- Name: COLUMN msteams_conversations.last_activity_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_conversations.last_activity_at IS 'Graph''s own last-activity stamp for the conversation, not ours. It is the only ordering signal triage has before capture exists.';


--
-- Name: COLUMN msteams_conversations.capture_started_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_conversations.capture_started_at IS 'When watching began. Capture runs forward from here and never backwards: there is no backfill, and a message predating this is one nobody consented to retain. Set on watch, left in place on unwatch so a re-watch shows the original start.';


--
-- Name: COLUMN msteams_conversations.membership_type; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_conversations.membership_type IS 'Graph channel membershipType: standard, private, or shared. NULL for chats. Private channels have membership separate from the team, so a rep who owns a team can list a private channel and still be forbidden from reading it.';


--
-- Name: COLUMN msteams_conversations.is_readable; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_conversations.is_readable IS 'Three states, deliberately. NULL = never probed. true = a message read succeeded. false = 403, almost always because the rep is not a member of a private channel. Watching a false is refused up front rather than producing a subscription that captures nothing.';


--
-- Name: COLUMN msteams_conversations.readability_error; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_conversations.readability_error IS 'What the probe got back. Surfaced to the rep verbatim-ish, because the remedy — ask a channel owner to add you — is something only they can action.';


--
-- Name: msteams_conversations_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.msteams_conversations_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: msteams_conversations_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.msteams_conversations_id_seq OWNED BY public.msteams_conversations.id;


--
-- Name: msteams_message_attachments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.msteams_message_attachments (
    id integer NOT NULL,
    org_id integer NOT NULL,
    message_id integer NOT NULL,
    graph_attachment_id text,
    attachment_type text,
    file_name text,
    mime_type text,
    content_url text,
    snapshot_file_name text,
    snapshot_mime_type text,
    snapshot_web_url text,
    storage_file_id integer,
    media_status text DEFAULT 'linked'::text NOT NULL,
    last_checked_at timestamp with time zone,
    removed_by integer,
    removed_at timestamp with time zone,
    removed_reason text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT msteams_attachments_status_chk CHECK ((media_status = ANY (ARRAY['linked'::text, 'stored'::text, 'unreachable'::text, 'skipped'::text, 'removed'::text])))
);


--
-- Name: TABLE msteams_message_attachments; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.msteams_message_attachments IS 'Teams attachments as REFERENCES into OneDrive or SharePoint. Phase 1 stores the pointer and fetches no bytes, which is why config/teamsScopes.js deliberately does not request Files.Read.All.';


--
-- Name: COLUMN msteams_message_attachments.media_status; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_message_attachments.media_status IS 'linked = we hold a reference and it last resolved. stored = bytes copied into storage_files (not phase 1). unreachable = the pointer stopped resolving — moved, unshared, or the owner left. This replaces WhatsApp''s ''expired'', which existed because Meta reaps media on a schedule; nobody reaps a customer''s SharePoint. skipped = deliberately not captured. removed = a human took it out.';


--
-- Name: msteams_message_attachments_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.msteams_message_attachments_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: msteams_message_attachments_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.msteams_message_attachments_id_seq OWNED BY public.msteams_message_attachments.id;


--
-- Name: msteams_messages; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.msteams_messages (
    id integer NOT NULL,
    org_id integer NOT NULL,
    conversation_id integer NOT NULL,
    thread_id integer NOT NULL,
    graph_message_id text NOT NULL,
    reply_to_graph_id text,
    from_entra_id text,
    from_user_id integer,
    from_display_name text,
    message_type text DEFAULT 'message'::text NOT NULL,
    body_original text,
    body_current text,
    body_text text,
    content_type text,
    mentions jsonb,
    importance text,
    has_attachments boolean DEFAULT false NOT NULL,
    sent_at timestamp with time zone NOT NULL,
    captured_at timestamp with time zone DEFAULT now() NOT NULL,
    edited_at timestamp with time zone,
    deleted_at timestamp with time zone,
    handover_id integer,
    attribution_source text,
    moved_by integer,
    moved_at timestamp with time zone,
    excluded_at timestamp with time zone,
    excluded_by integer,
    exclude_reason text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    is_system_event boolean DEFAULT false NOT NULL,
    event_type text,
    CONSTRAINT msteams_messages_attribution_chk CHECK (((attribution_source IS NULL) OR (attribution_source = ANY (ARRAY['binding'::text, 'thread_root'::text, 'mention'::text, 'subject'::text, 'manual'::text])))),
    CONSTRAINT msteams_messages_attribution_shape_chk CHECK ((((handover_id IS NULL) AND (attribution_source IS NULL)) OR ((handover_id IS NOT NULL) AND (attribution_source IS NOT NULL)))),
    CONSTRAINT msteams_messages_exclude_shape_chk CHECK ((((excluded_at IS NULL) AND (excluded_by IS NULL)) OR ((excluded_at IS NOT NULL) AND (excluded_by IS NOT NULL) AND (exclude_reason IS NOT NULL) AND (btrim(exclude_reason) <> ''::text)))),
    CONSTRAINT msteams_messages_type_shape_chk CHECK (((message_type IS NOT NULL) AND (btrim(message_type) <> ''::text)))
);


--
-- Name: TABLE msteams_messages; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.msteams_messages IS 'Captured Teams messages. Both bodies are kept: body_original is frozen at capture and is what play evidence resolves to; body_current follows edits and is what the timeline renders. A Teams delete marks deleted_at and stops rendering but keeps the row, so evidence pointing at it still resolves.';


--
-- Name: COLUMN msteams_messages.from_entra_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_messages.from_entra_id IS 'The sender''s Entra object id from chatMessage.from.user.id. NULL on system messages, where Graph sends from: null — confirmed against the live tenant, not assumed. For those, the actors are inside eventDetail instead.';


--
-- Name: COLUMN msteams_messages.from_user_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_messages.from_user_id IS 'The resolved GoWarmCRM user, matched via from_entra_id. NULL for external participants, who are recorded and rendered but not linked.';


--
-- Name: COLUMN msteams_messages.message_type; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_messages.message_type IS 'Graph''s messageType, stored VERBATIM and deliberately unconstrained. The live tenant returns ''unknownFutureValue'' for call-started and call-ended messages — OData''s signal for an open enum — so a value list here would turn every future Microsoft addition into a failed write. Classify with is_system_event, not with this.';


--
-- Name: COLUMN msteams_messages.body_original; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_messages.body_original IS 'The body as first captured, never updated. Same principle as 2026_124''s snapshot_* columns on play_evidence: what was ACCEPTED, not what it later became. Evidence resolves here.';


--
-- Name: COLUMN msteams_messages.body_current; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_messages.body_current IS 'Follows changeType=updated notifications. What the timeline renders, with an edited marker when edited_at is set.';


--
-- Name: COLUMN msteams_messages.mentions; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_messages.mentions IS 'Graph''s mentions array, stored whole. Carries resolved user and tag ids, which makes mention-based project matching deterministic rather than a regex over free text — the main attribution advantage Teams has over WhatsApp.';


--
-- Name: COLUMN msteams_messages.deleted_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_messages.deleted_at IS 'Set on changeType=deleted. Stops timeline rendering; does NOT remove the row, because evidence referencing it must still resolve. Genuine removal is a human act via excluded_at.';


--
-- Name: COLUMN msteams_messages.is_system_event; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_messages.is_system_event IS 'True when Graph attached an eventDetail block — call started, member added, chat renamed. Derived from the PRESENCE of eventDetail rather than from messageType, which is an open enum and unreliable for this. Excluded from the project timeline by default: a handover does not need call-started for every meeting a rep attended.';


--
-- Name: COLUMN msteams_messages.event_type; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_messages.event_type IS 'The eventDetail @odata.type, e.g. #microsoft.graph.callEndedEventMessageDetail. Kept so "what kind of system message" is answerable without reparsing a body.';


--
-- Name: msteams_messages_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.msteams_messages_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: msteams_messages_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.msteams_messages_id_seq OWNED BY public.msteams_messages.id;


--
-- Name: msteams_subscriptions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.msteams_subscriptions (
    id integer NOT NULL,
    org_id integer NOT NULL,
    connection_id integer NOT NULL,
    conversation_id integer NOT NULL,
    subscription_id text NOT NULL,
    resource_path text NOT NULL,
    client_state text NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    last_renewed_at timestamp with time zone,
    renewal_failures integer DEFAULT 0 NOT NULL,
    last_error text,
    status text DEFAULT 'active'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    graph_id text,
    owner_connection_id integer,
    failed_over_from integer,
    failover_count integer DEFAULT 0 NOT NULL,
    last_failover_at timestamp with time zone,
    CONSTRAINT msteams_subscriptions_status_chk CHECK ((status = ANY (ARRAY['active'::text, 'expiring'::text, 'expired'::text, 'failed'::text, 'deleted'::text])))
);


--
-- Name: TABLE msteams_subscriptions; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.msteams_subscriptions IS 'Graph change-notification subscriptions, one per watched conversation. Created empty by 2026_125; written by 2026_126. Mirrored locally rather than listed from Graph because a silently dropped subscription does not appear in a list — you find it by noticing messages stopped.';


--
-- Name: COLUMN msteams_subscriptions.resource_path; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_subscriptions.resource_path IS 'The resource we subscribed to, stored rather than rebuilt. If a channel moves between teams, the subscription to DELETE is the one at the OLD path; a rebuilt path would leak it.';


--
-- Name: COLUMN msteams_subscriptions.client_state; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_subscriptions.client_state IS 'Secret echoed by Graph on every notification. A notification that does not match it is discarded — the only thing protecting the webhook from anyone who learns the URL.';


--
-- Name: COLUMN msteams_subscriptions.status; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_subscriptions.status IS 'active = live. expiring = inside the renewal window, the sweep will extend it. expired = lapsed, needs recreating not renewing. failed = renewal_failures exhausted, a human should look. deleted = torn down on unwatch, kept briefly for audit.';


--
-- Name: COLUMN msteams_subscriptions.graph_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_subscriptions.graph_id IS 'Denormalised from msteams_conversations so the uniqueness rule Graph actually enforces — one subscription per app-and-conversation — can be a unique index. A unique index cannot reach through a join, and the conversation_id key it replaces could not see two reps watching the same channel.';


--
-- Name: COLUMN msteams_subscriptions.owner_connection_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_subscriptions.owner_connection_id IS 'Whose delegated token holds this subscription and is used to renew it. May differ from connection_id after a failover; connection_id records who originally created it.';


--
-- Name: COLUMN msteams_subscriptions.failed_over_from; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_subscriptions.failed_over_from IS 'The connection that owned this before a renewal failure moved it. Kept so the original rep''s broken connection still gets fixed rather than being silently papered over by the failover.';


--
-- Name: msteams_subscriptions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.msteams_subscriptions_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: msteams_subscriptions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.msteams_subscriptions_id_seq OWNED BY public.msteams_subscriptions.id;


--
-- Name: msteams_threads; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.msteams_threads (
    id integer NOT NULL,
    org_id integer NOT NULL,
    conversation_id integer NOT NULL,
    root_graph_id text NOT NULL,
    subject text,
    handover_id integer,
    attribution_source text,
    attributed_at timestamp with time zone,
    attributed_by integer,
    first_message_at timestamp with time zone,
    last_message_at timestamp with time zone,
    message_count integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT msteams_threads_attribution_chk CHECK (((attribution_source IS NULL) OR (attribution_source = ANY (ARRAY['binding'::text, 'thread_root'::text, 'mention'::text, 'subject'::text, 'manual'::text])))),
    CONSTRAINT msteams_threads_attribution_shape_chk CHECK ((((handover_id IS NULL) AND (attribution_source IS NULL)) OR ((handover_id IS NOT NULL) AND (attribution_source IS NOT NULL))))
);


--
-- Name: TABLE msteams_threads; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.msteams_threads IS 'A rooted reply chain in a channel, or the single flat thread of a chat. Channel threading is the strongest attribution signal in this integration and has no WhatsApp equivalent: attribute the root once and every reply inherits deterministically, which is what makes a multi-project channel workable.';


--
-- Name: COLUMN msteams_threads.attribution_source; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.msteams_threads.attribution_source IS 'binding = inherited from a project-bound conversation. thread_root = inherited from this thread''s root message. mention = matched a structured mention. subject = matched the thread subject. manual = a human moved it. Never NULL when handover_id is set.';


--
-- Name: msteams_threads_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.msteams_threads_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: msteams_threads_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.msteams_threads_id_seq OWNED BY public.msteams_threads.id;


--
-- Name: notification_deliveries; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.notification_deliveries (
    id integer NOT NULL,
    org_id integer NOT NULL,
    user_id integer,
    notification_id integer,
    channel character varying(20) NOT NULL,
    recipient text,
    subject text,
    status character varying(20) DEFAULT 'sent'::character varying NOT NULL,
    reason text,
    metadata jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_notif_delivery_channel CHECK (((channel)::text = ANY ((ARRAY['in_app'::character varying, 'email'::character varying, 'slack'::character varying, 'teams'::character varying, 'push'::character varying])::text[]))),
    CONSTRAINT chk_notif_delivery_status CHECK (((status)::text = ANY ((ARRAY['sent'::character varying, 'failed'::character varying, 'skipped'::character varying])::text[])))
);


--
-- Name: TABLE notification_deliveries; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.notification_deliveries IS 'Audit log of notification delivery attempts: who/when/channel/status. One row per attempt; multiple channels per logical notification.';


--
-- Name: notification_deliveries_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.notification_deliveries_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: notification_deliveries_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.notification_deliveries_id_seq OWNED BY public.notification_deliveries.id;


--
-- Name: notifications; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.notifications (
    id integer NOT NULL,
    org_id integer NOT NULL,
    user_id integer NOT NULL,
    type character varying(50) NOT NULL,
    title text NOT NULL,
    body text,
    entity_type character varying(50),
    entity_id integer,
    metadata jsonb DEFAULT '{}'::jsonb,
    read_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: notifications_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.notifications_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: notifications_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.notifications_id_seq OWNED BY public.notifications.id;


--
-- Name: oauth_tokens; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.oauth_tokens (
    id integer NOT NULL,
    user_id integer NOT NULL,
    provider character varying(50) NOT NULL,
    access_token text NOT NULL,
    refresh_token text,
    expires_at timestamp without time zone,
    account_data jsonb,
    created_at timestamp without time zone DEFAULT now(),
    updated_at timestamp without time zone DEFAULT now(),
    org_id integer NOT NULL,
    webhook_config jsonb DEFAULT '{}'::jsonb NOT NULL
);


--
-- Name: TABLE oauth_tokens; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.oauth_tokens IS 'Stores OAuth tokens for external services like Outlook';


--
-- Name: oauth_tokens_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.oauth_tokens_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: oauth_tokens_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.oauth_tokens_id_seq OWNED BY public.oauth_tokens.id;


--
-- Name: org_action_config; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.org_action_config (
    id integer NOT NULL,
    org_id integer NOT NULL,
    ai_settings jsonb DEFAULT '{}'::jsonb NOT NULL,
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    updated_by integer,
    call_settings jsonb DEFAULT '{}'::jsonb NOT NULL,
    enrichment jsonb DEFAULT '{}'::jsonb NOT NULL,
    campaign_settings jsonb DEFAULT '{}'::jsonb NOT NULL,
    prospecting_escalation jsonb DEFAULT '{}'::jsonb NOT NULL,
    linkedin_automation jsonb DEFAULT '{}'::jsonb NOT NULL,
    network_jobchange jsonb DEFAULT '{}'::jsonb NOT NULL,
    sales_resolver jsonb DEFAULT '{}'::jsonb NOT NULL,
    activity_report jsonb
);


--
-- Name: TABLE org_action_config; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.org_action_config IS 'Org-level AI defaults for the action system. Users override per-field in action_config.ai_settings.';


--
-- Name: COLUMN org_action_config.ai_settings; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.org_action_config.ai_settings IS 'Shape: { master_enabled, modules: { deals, straps, clm, prospecting },
            generation_mode: ["playbook","rules","ai"],
            ai_provider: "anthropic"|"openai"|"gemini",
            default_model: string }';


--
-- Name: COLUMN org_action_config.linkedin_automation; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.org_action_config.linkedin_automation IS 'Optional LinkedIn connection-request auto-send. Org-admin master toggle + defensive guardrails (daily cap, jitter band, human-hours window, lease ttl). Empty = SYSTEM_DEFAULTS (disabled). Per-user opt-in lives in user_preferences.preferences->''linkedin_auto_connect''.';


--
-- Name: COLUMN org_action_config.network_jobchange; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.org_action_config.network_jobchange IS 'Org-level network job-change config (partial, merged over SYSTEM_DEFAULTS by NetworkJobChangeConfig): auto_promote_on_move (D2), notify_scope (D10), export_cadence (D5). Per-user overrides in user_preferences.preferences->''network_jobchange''.';


--
-- Name: COLUMN org_action_config.sales_resolver; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.org_action_config.sales_resolver IS 'Background Sales-Nav URL resolver ORG policy (hard ceiling). Keys (all optional; services/salesResolverPolicy.js supplies defaults): enabled (default false, opt-in), max_per_user_per_day (default 100), min_gap_seconds (default 45), quiet_hours {start,end} local (default 22:00–07:00), require_presence (default true). Per-user prefs in user_preferences.preferences->''sales_resolver'' may only tighten these; effective policy = element-wise min(user, org).';


--
-- Name: COLUMN org_action_config.activity_report; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.org_action_config.activity_report IS 'Org-default roll-up definition for the Activity reporting tab (numerator/denominator over action-state atoms). NULL = system default. User-level saved definitions live in user_preferences.preferences.activity_report.';


--
-- Name: org_action_config_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.org_action_config_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: org_action_config_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.org_action_config_id_seq OWNED BY public.org_action_config.id;


--
-- Name: org_email_domains; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.org_email_domains (
    id integer NOT NULL,
    org_id integer NOT NULL,
    domain text NOT NULL,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: org_email_domains_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.org_email_domains_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: org_email_domains_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.org_email_domains_id_seq OWNED BY public.org_email_domains.id;


--
-- Name: org_functions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.org_functions (
    id integer NOT NULL,
    org_id integer NOT NULL,
    key character varying(100) NOT NULL,
    label character varying(255),
    placeholders jsonb DEFAULT '{}'::jsonb NOT NULL,
    active boolean DEFAULT true NOT NULL,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE org_functions; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.org_functions IS 'Org deltas over the code-level system function taxonomy (FunctionTaxonomyService.SYSTEM_FUNCTIONS). Row key matching a system key = partial override; new key = org-added function. placeholders is a PARTIAL map {leader|head|team|hire|tool → {label, keywords[]}} merged over the default.';


--
-- Name: org_functions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.org_functions_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: org_functions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.org_functions_id_seq OWNED BY public.org_functions.id;


--
-- Name: org_hierarchy; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.org_hierarchy (
    id integer NOT NULL,
    org_id integer NOT NULL,
    user_id integer NOT NULL,
    reports_to integer,
    hierarchy_role character varying(50) DEFAULT 'rep'::character varying,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now(),
    relationship_type character varying(10) DEFAULT 'solid'::character varying,
    CONSTRAINT chk_no_self_report CHECK ((user_id <> reports_to))
);


--
-- Name: org_hierarchy_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.org_hierarchy_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: org_hierarchy_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.org_hierarchy_id_seq OWNED BY public.org_hierarchy.id;


--
-- Name: org_integrations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.org_integrations (
    id integer NOT NULL,
    org_id integer NOT NULL,
    integration_type character varying(50) NOT NULL,
    credentials jsonb DEFAULT '{}'::jsonb NOT NULL,
    config jsonb DEFAULT '{}'::jsonb NOT NULL,
    status character varying(50) DEFAULT 'pending'::character varying NOT NULL,
    last_synced_at timestamp without time zone,
    error_message text,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    instance_url character varying(500),
    connected_by integer,
    connected_at timestamp with time zone,
    sync_status character varying(50) DEFAULT 'idle'::character varying NOT NULL,
    last_sync_at timestamp with time zone,
    last_sync_error text,
    settings jsonb DEFAULT '{}'::jsonb NOT NULL,
    provider character varying(50)
);


--
-- Name: TABLE org_integrations; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.org_integrations IS 'Per-org OAuth tokens and integration config. Replaces per-user oauth_tokens for org-level integrations.';


--
-- Name: COLUMN org_integrations.credentials; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.org_integrations.credentials IS 'Encrypt access_token and refresh_token at app layer before storing. Never log this column.';


--
-- Name: org_integrations_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.org_integrations_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: org_integrations_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.org_integrations_id_seq OWNED BY public.org_integrations.id;


--
-- Name: org_invitations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.org_invitations (
    id integer NOT NULL,
    org_id integer NOT NULL,
    email character varying(255) NOT NULL,
    role character varying(50) DEFAULT 'member'::character varying NOT NULL,
    token character varying(255) NOT NULL,
    invited_by integer,
    accepted_at timestamp without time zone,
    expires_at timestamp without time zone DEFAULT (CURRENT_TIMESTAMP + '7 days'::interval) NOT NULL,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    message text,
    modules jsonb DEFAULT '[]'::jsonb NOT NULL,
    role_id integer,
    context_type text,
    context_id integer,
    reports_to integer,
    status text DEFAULT 'approved'::text NOT NULL,
    approved_by integer,
    requested_by integer,
    CONSTRAINT org_invitations_status_chk CHECK ((status = ANY (ARRAY['pending_approval'::text, 'approved'::text, 'accepted'::text, 'rejected'::text])))
);


--
-- Name: org_invitations_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.org_invitations_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: org_invitations_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.org_invitations_id_seq OWNED BY public.org_invitations.id;


--
-- Name: org_invites; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.org_invites (
    id integer NOT NULL,
    org_id integer NOT NULL,
    email character varying(255) NOT NULL,
    role character varying(50) DEFAULT 'member'::character varying NOT NULL,
    token character varying(64) NOT NULL,
    invited_by integer,
    expires_at timestamp with time zone NOT NULL,
    accepted_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: org_invites_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.org_invites_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: org_invites_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.org_invites_id_seq OWNED BY public.org_invites.id;


--
-- Name: org_roles_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.org_roles_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: org_roles_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.org_roles_id_seq OWNED BY public.org_roles.id;


--
-- Name: org_skill_installs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.org_skill_installs (
    id integer NOT NULL,
    org_id integer NOT NULL,
    skill_name character varying(100) NOT NULL,
    bundle_id integer NOT NULL,
    installed_by integer,
    installed_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE org_skill_installs; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.org_skill_installs IS 'Explicit skill-version pins per org. Absence of a row = follow the newest platform bundle (or disk). Delete the row to unpin. Introduced 2026_63.';


--
-- Name: org_skill_installs_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.org_skill_installs_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: org_skill_installs_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.org_skill_installs_id_seq OWNED BY public.org_skill_installs.id;


--
-- Name: org_slack_installs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.org_slack_installs (
    org_id integer NOT NULL,
    slack_team_id text NOT NULL,
    slack_team_name text,
    bot_user_id text,
    bot_token_ciphertext bytea NOT NULL,
    bot_token_iv bytea NOT NULL,
    bot_token_tag bytea NOT NULL,
    bot_token_last4 text,
    authed_user_id integer,
    scopes text,
    default_channel_id text,
    status text DEFAULT 'active'::text NOT NULL,
    installed_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT org_slack_installs_status_chk CHECK ((status = ANY (ARRAY['active'::text, 'revoked'::text])))
);


--
-- Name: org_status_labels; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.org_status_labels (
    id bigint NOT NULL,
    org_id integer NOT NULL,
    entity_class text NOT NULL,
    canonical_status text NOT NULL,
    display_label text NOT NULL,
    display_order integer DEFAULT 0 NOT NULL,
    color text,
    is_hidden boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT osl_entity_chk CHECK ((entity_class = ANY (ARRAY['action'::text, 'play'::text, 'commitment'::text]))),
    CONSTRAINT osl_status_chk CHECK ((((entity_class = ANY (ARRAY['action'::text, 'play'::text])) AND (canonical_status = ANY (ARRAY['not_started'::text, 'in_progress'::text, 'blocked'::text, 'snoozed'::text, 'completed'::text, 'skipped'::text, 'cancelled'::text]))) OR ((entity_class = 'commitment'::text) AND (canonical_status = ANY (ARRAY['open'::text, 'in_progress'::text, 'met'::text, 'waived'::text, 'breached'::text])))))
);


--
-- Name: TABLE org_status_labels; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.org_status_labels IS 'Per-org display labels for the CLOSED canonical status vocabulary. Relabelling only — orgs cannot add, remove or merge states. Applied at API serialization; never used in query predicates.';


--
-- Name: org_status_labels_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.org_status_labels_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: org_status_labels_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.org_status_labels_id_seq OWNED BY public.org_status_labels.id;


--
-- Name: org_storage_accounts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.org_storage_accounts (
    id integer NOT NULL,
    org_id integer NOT NULL,
    provider character varying(50) NOT NULL,
    email character varying(255),
    label text,
    access_token text NOT NULL,
    refresh_token text,
    expires_at timestamp with time zone,
    account_data jsonb DEFAULT '{}'::jsonb NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    last_error text,
    last_error_at timestamp with time zone,
    last_used_at timestamp with time zone,
    connected_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT org_storage_accounts_provider_chk CHECK (((provider)::text = ANY ((ARRAY['googledrive'::character varying, 'onedrive'::character varying])::text[])))
);


--
-- Name: TABLE org_storage_accounts; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.org_storage_accounts IS 'An org-level cloud storage credential used to write WhatsApp attachments into the customer''s own storage. Not a per-user token: the webhook has no signed-in user, and a personal token would stop capture the day that person left. Optional — Google orgs using a Shared Drive do not need one, because a Shared Drive already owns its files.';


--
-- Name: COLUMN org_storage_accounts.email; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.org_storage_accounts.email IS 'The connected account, shown in Settings so an admin can see WHICH account is wired up. The common mistake is connecting while signed in as yourself instead of the service account.';


--
-- Name: org_storage_accounts_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.org_storage_accounts_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: org_storage_accounts_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.org_storage_accounts_id_seq OWNED BY public.org_storage_accounts.id;


--
-- Name: org_twilio_accounts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.org_twilio_accounts (
    org_id integer NOT NULL,
    subaccount_sid text NOT NULL,
    auth_token_ciphertext bytea NOT NULL,
    auth_token_iv bytea NOT NULL,
    auth_token_tag bytea NOT NULL,
    auth_token_last4 text,
    api_key_sid text,
    api_key_secret_ciphertext bytea,
    api_key_secret_iv bytea,
    api_key_secret_tag bytea,
    api_key_secret_last4 text,
    twiml_app_sid text,
    status text DEFAULT 'active'::text NOT NULL,
    friendly_name text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT org_twilio_accounts_status_chk CHECK ((status = ANY (ARRAY['active'::text, 'suspended'::text, 'closed'::text])))
);


--
-- Name: org_users; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.org_users (
    org_id integer NOT NULL,
    user_id integer NOT NULL,
    role character varying(50) DEFAULT 'member'::character varying NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    invited_by integer,
    joined_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    CONSTRAINT org_users_role_check CHECK (((role)::text = ANY ((ARRAY['owner'::character varying, 'admin'::character varying, 'member'::character varying, 'viewer'::character varying])::text[])))
);


--
-- Name: TABLE org_users; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.org_users IS 'Many-to-many: users can belong to multiple orgs. JWT scopes one org per session.';


--
-- Name: org_whatsapp_accounts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.org_whatsapp_accounts (
    org_id integer NOT NULL,
    waba_id text NOT NULL,
    phone_number_id text NOT NULL,
    display_phone_number text,
    business_id text,
    verified_name text,
    access_token_ciphertext bytea NOT NULL,
    access_token_iv bytea NOT NULL,
    access_token_tag bytea NOT NULL,
    access_token_last4 text,
    app_secret_ciphertext bytea,
    app_secret_iv bytea,
    app_secret_tag bytea,
    webhook_verify_token text,
    provider text DEFAULT 'meta_cloud'::text NOT NULL,
    is_official_business_account boolean DEFAULT false NOT NULL,
    groups_enabled boolean DEFAULT false NOT NULL,
    quality_rating text,
    messaging_limit_tier text,
    status text DEFAULT 'active'::text NOT NULL,
    connected_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT org_whatsapp_accounts_provider_chk CHECK ((provider = ANY (ARRAY['meta_cloud'::text, 'twilio'::text]))),
    CONSTRAINT org_whatsapp_accounts_status_chk CHECK ((status = ANY (ARRAY['active'::text, 'suspended'::text, 'revoked'::text])))
);


--
-- Name: TABLE org_whatsapp_accounts; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.org_whatsapp_accounts IS 'Per-org WhatsApp Business Account. provider=meta_cloud talks to Graph directly; provider=twilio routes through the org''s existing Twilio subaccount (org_twilio_accounts). Groups API requires meta_cloud + is_official_business_account.';


--
-- Name: COLUMN org_whatsapp_accounts.is_official_business_account; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.org_whatsapp_accounts.is_official_business_account IS 'Meta OBA status. Gates the Groups API — without it, group creation returns a permissions error regardless of scopes.';


--
-- Name: organizations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.organizations (
    id integer NOT NULL,
    name character varying(255) NOT NULL,
    slug character varying(100) NOT NULL,
    plan character varying(50) DEFAULT 'starter'::character varying NOT NULL,
    status character varying(50) DEFAULT 'active'::character varying NOT NULL,
    settings jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    max_users integer DEFAULT 10 NOT NULL,
    notes text,
    suspended_at timestamp with time zone,
    suspended_by integer,
    type character varying(50) DEFAULT 'standard'::character varying NOT NULL,
    converted_to_standard_at timestamp with time zone,
    CONSTRAINT organizations_plan_check CHECK (((plan)::text = ANY ((ARRAY['free'::character varying, 'starter'::character varying, 'pro'::character varying, 'enterprise'::character varying])::text[]))),
    CONSTRAINT organizations_status_check CHECK (((status)::text = ANY ((ARRAY['active'::character varying, 'suspended'::character varying, 'trial'::character varying, 'cancelled'::character varying])::text[]))),
    CONSTRAINT organizations_type_check CHECK (((type)::text = ANY ((ARRAY['standard'::character varying, 'assessment'::character varying])::text[])))
);


--
-- Name: TABLE organizations; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.organizations IS 'Root tenant table. Every data row in the system belongs to one org.';


--
-- Name: COLUMN organizations.slug; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.organizations.slug IS 'URL-safe unique identifier, e.g. acme-corp';


--
-- Name: COLUMN organizations.settings; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.organizations.settings IS 'JSONB org-level config: branding, pipeline, action_types, ai, notifications, custom_fields, permissions';


--
-- Name: organizations_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.organizations_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: organizations_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.organizations_id_seq OWNED BY public.organizations.id;


--
-- Name: password_reset_tokens; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.password_reset_tokens (
    id integer NOT NULL,
    user_id integer NOT NULL,
    token_hash character varying(64) NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    used_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: password_reset_tokens_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.password_reset_tokens_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: password_reset_tokens_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.password_reset_tokens_id_seq OWNED BY public.password_reset_tokens.id;


--
-- Name: pipeline_stages; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.pipeline_stages (
    id integer NOT NULL,
    org_id integer NOT NULL,
    pipeline character varying(100) NOT NULL,
    key character varying(100) NOT NULL,
    name character varying(255) NOT NULL,
    stage_type character varying(50) DEFAULT 'custom'::character varying,
    sort_order integer DEFAULT 0,
    is_active boolean DEFAULT true,
    is_terminal boolean DEFAULT false,
    is_system boolean DEFAULT false,
    color character varying(20),
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now()
);


--
-- Name: pipeline_stages_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.pipeline_stages_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: pipeline_stages_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.pipeline_stages_id_seq OWNED BY public.pipeline_stages.id;


--
-- Name: platform_esign_tokens; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.platform_esign_tokens (
    provider text NOT NULL,
    access_token text,
    refresh_token text,
    token_expiry bigint,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now()
);


--
-- Name: platform_settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.platform_settings (
    key character varying(100) NOT NULL,
    value jsonb DEFAULT '{}'::jsonb NOT NULL,
    updated_by integer,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: play_due_date_revisions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.play_due_date_revisions (
    id integer NOT NULL,
    org_id integer NOT NULL,
    source_module text NOT NULL,
    project_play_instance_id integer,
    deal_play_instance_id integer,
    contract_play_instance_id integer,
    from_due_date date,
    to_due_date date,
    reason text,
    is_rebaseline boolean DEFAULT false NOT NULL,
    previous_baseline_date date,
    revised_by integer NOT NULL,
    revised_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT play_due_date_revisions_module_chk CHECK ((source_module = ANY (ARRAY['project'::text, 'deal'::text, 'contract'::text]))),
    CONSTRAINT play_due_date_revisions_one_entity_chk CHECK ((((
CASE
    WHEN (project_play_instance_id IS NOT NULL) THEN 1
    ELSE 0
END +
CASE
    WHEN (deal_play_instance_id IS NOT NULL) THEN 1
    ELSE 0
END) +
CASE
    WHEN (contract_play_instance_id IS NOT NULL) THEN 1
    ELSE 0
END) = 1)),
    CONSTRAINT play_due_date_revisions_rebaseline_reason_chk CHECK (((is_rebaseline = false) OR ((reason IS NOT NULL) AND (btrim(reason) <> ''::text))))
);


--
-- Name: play_due_date_revisions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.play_due_date_revisions_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: play_due_date_revisions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.play_due_date_revisions_id_seq OWNED BY public.play_due_date_revisions.id;


--
-- Name: play_evidence; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.play_evidence (
    id integer NOT NULL,
    org_id integer NOT NULL,
    project_play_instance_id integer,
    channel text DEFAULT 'whatsapp'::text NOT NULL,
    whatsapp_message_id integer,
    snapshot_body text,
    snapshot_sender text,
    snapshot_sent_at timestamp with time zone,
    snapshot_thread_id integer,
    note text,
    accepted_by integer NOT NULL,
    accepted_at timestamp with time zone DEFAULT now() NOT NULL,
    revoked_at timestamp with time zone,
    revoked_by integer,
    revoke_reason text,
    storage_file_id integer,
    snapshot_file_name text,
    snapshot_mime_type text,
    snapshot_file_size bigint,
    snapshot_web_url text,
    msteams_message_id integer,
    daily_work_entry_id integer,
    CONSTRAINT play_evidence_channel_chk CHECK ((channel = ANY (ARRAY['whatsapp'::text, 'email'::text, 'file'::text, 'manual'::text, 'teams'::text]))),
    CONSTRAINT play_evidence_parent_shape_chk CHECK ((num_nonnulls(project_play_instance_id, daily_work_entry_id) = 1)),
    CONSTRAINT play_evidence_revoke_shape_chk CHECK ((((revoked_at IS NULL) AND (revoked_by IS NULL)) OR ((revoked_at IS NOT NULL) AND (revoked_by IS NOT NULL) AND (revoke_reason IS NOT NULL) AND (btrim(revoke_reason) <> ''::text)))),
    CONSTRAINT play_evidence_source_shape_chk CHECK ((((channel <> 'whatsapp'::text) OR (whatsapp_message_id IS NOT NULL)) AND ((channel <> 'file'::text) OR (storage_file_id IS NOT NULL)) AND ((channel <> 'teams'::text) OR (msteams_message_id IS NOT NULL))))
);


--
-- Name: COLUMN play_evidence.storage_file_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.play_evidence.storage_file_id IS 'The uploaded file accepted as evidence (channel = ''file''), or — for channel = ''whatsapp'' — the stored copy of that message''s media. Live link only: NULL once the storage_files row is gone. The snapshot_* columns carry what was actually accepted.';


--
-- Name: COLUMN play_evidence.snapshot_web_url; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.play_evidence.snapshot_web_url IS 'Provider URL as it stood at acceptance. Kept alongside storage_file_id because a file can be moved or unshared in Drive/OneDrive afterwards, and the audit record should still say what was approved.';


--
-- Name: COLUMN play_evidence.msteams_message_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.play_evidence.msteams_message_id IS 'The Teams message backing this evidence. Resolves to msteams_messages.body_original — the body frozen at capture — so a later edit in Teams cannot change what a play was built on.';


--
-- Name: play_evidence_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.play_evidence_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: play_evidence_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.play_evidence_id_seq OWNED BY public.play_evidence.id;


--
-- Name: play_note_attachments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.play_note_attachments (
    id integer NOT NULL,
    org_id integer NOT NULL,
    play_note_id integer NOT NULL,
    storage_file_id integer,
    file_name text NOT NULL,
    mime_type text,
    file_size bigint,
    web_url text,
    uploaded_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT play_note_attachments_name_not_blank_chk CHECK ((btrim(file_name) <> ''::text))
);


--
-- Name: TABLE play_note_attachments; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.play_note_attachments IS 'Files attached to one note on a project checklist task. Content lives in the org''s Drive/OneDrive via storage_files; this row holds the reference plus a snapshot of the file''s identity so a withdrawn or moved file still reads as what was attached. Cascades with its note.';


--
-- Name: play_note_attachments_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.play_note_attachments_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: play_note_attachments_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.play_note_attachments_id_seq OWNED BY public.play_note_attachments.id;


--
-- Name: play_notes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.play_notes (
    id integer NOT NULL,
    org_id integer NOT NULL,
    project_play_instance_id integer,
    author_id integer,
    body text NOT NULL,
    note_type character varying(30) DEFAULT 'comment'::character varying NOT NULL,
    is_internal boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    deleted_at timestamp with time zone,
    deleted_by integer,
    daily_work_entry_id integer,
    CONSTRAINT play_notes_body_not_blank_chk CHECK ((btrim(body) <> ''::text)),
    CONSTRAINT play_notes_delete_shape_chk CHECK ((((deleted_at IS NULL) AND (deleted_by IS NULL)) OR ((deleted_at IS NOT NULL) AND (deleted_by IS NOT NULL)))),
    CONSTRAINT play_notes_note_type_check CHECK (((note_type)::text = ANY (ARRAY[('comment'::character varying)::text, ('blocker'::character varying)::text, ('decision'::character varying)::text, ('system'::character varying)::text]))),
    CONSTRAINT play_notes_parent_shape_chk CHECK ((num_nonnulls(project_play_instance_id, daily_work_entry_id) = 1))
);


--
-- Name: TABLE play_notes; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.play_notes IS 'Append-only running commentary on one project checklist task (project_play_instances). Distinct from project_play_instances.completion_note, which is the single sentence written when the task is closed, and from play_evidence, which is an artefact accepted as proof. Notes may be added to a task in any status, open or closed.';


--
-- Name: COLUMN play_notes.is_internal; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.play_notes.is_internal IS 'TRUE = delivery side only. Hidden from project members whose project_members.side is ''internal_customer'' — the person who signs the work off. Has no effect on a customer project: external stakeholders have no login and never read this table.';


--
-- Name: COLUMN play_notes.deleted_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.play_notes.deleted_at IS 'Soft delete. The row is retained so that a withdrawn note is still attributable; reads exclude it. Set by the author or by someone who can manage the project.';


--
-- Name: play_notes_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.play_notes_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: play_notes_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.play_notes_id_seq OWNED BY public.play_notes.id;


--
-- Name: playbook_play_roles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.playbook_play_roles (
    id integer NOT NULL,
    play_id integer NOT NULL,
    role_id integer NOT NULL,
    ownership_type text DEFAULT 'co_owner'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT playbook_play_roles_ownership_type_check CHECK ((ownership_type = ANY (ARRAY['owner'::text, 'co_owner'::text])))
);


--
-- Name: playbook_play_roles_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.playbook_play_roles_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: playbook_play_roles_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.playbook_play_roles_id_seq OWNED BY public.playbook_play_roles.id;


--
-- Name: playbook_plays; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.playbook_plays (
    id integer NOT NULL,
    playbook_id integer NOT NULL,
    org_id integer NOT NULL,
    stage_key text NOT NULL,
    title text NOT NULL,
    description text,
    channel text,
    template_id integer,
    sort_order integer DEFAULT 0 NOT NULL,
    execution_type text DEFAULT 'parallel'::text NOT NULL,
    depends_on integer[],
    is_gate boolean DEFAULT false NOT NULL,
    due_offset_days integer DEFAULT 3,
    priority text DEFAULT 'medium'::text,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    fire_conditions jsonb DEFAULT '[]'::jsonb NOT NULL,
    suggested_action text,
    unlocks_play_id integer,
    trigger_mode character varying(20) DEFAULT 'stage_change'::character varying NOT NULL,
    schedule_config jsonb,
    generation_mode character varying(20) DEFAULT 'template'::character varying NOT NULL,
    ai_config jsonb,
    version_number integer DEFAULT 1 NOT NULL,
    created_by integer,
    role_id integer,
    due_anchor character varying(20) DEFAULT 'created'::character varying NOT NULL,
    CONSTRAINT playbook_plays_due_anchor_check CHECK (((due_anchor)::text = ANY (ARRAY['created'::text, 'go_live'::text, 'project_start'::text]))),
    CONSTRAINT playbook_plays_generation_mode_check CHECK (((generation_mode)::text = ANY ((ARRAY['template'::character varying, 'ai'::character varying, 'hybrid'::character varying])::text[]))),
    CONSTRAINT playbook_plays_trigger_mode_check CHECK (((trigger_mode)::text = ANY ((ARRAY['on_demand'::character varying, 'stage_change'::character varying, 'scheduled'::character varying])::text[])))
);


--
-- Name: COLUMN playbook_plays.due_anchor; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.playbook_plays.due_anchor IS 'What due_offset_days is measured from. created = instantiation date (default, preserves existing behaviour for every sales play). go_live = sales_handovers.go_live_date, where due_offset_days is normally NEGATIVE (e.g. -14 for "UAT sign-off two weeks before go-live").';


--
-- Name: playbook_plays_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.playbook_plays_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: playbook_plays_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.playbook_plays_id_seq OWNED BY public.playbook_plays.id;


--
-- Name: playbook_registrations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.playbook_registrations (
    id integer NOT NULL,
    org_id integer NOT NULL,
    name character varying(255) NOT NULL,
    type character varying(50) NOT NULL,
    department character varying(100),
    owner_team_id integer,
    purpose text NOT NULL,
    entity_type character varying(50),
    trigger_mode character varying(20),
    conflict_rule character varying(30),
    eligibility_filter text,
    status character varying(20) DEFAULT 'draft'::character varying NOT NULL,
    stage character varying(30) DEFAULT 'draft'::character varying NOT NULL,
    submitter_id integer NOT NULL,
    reviewer_id integer,
    submitted_at timestamp with time zone,
    approved_at timestamp with time zone,
    approved_by integer,
    rejected_at timestamp with time zone,
    rejection_reason text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT playbook_registrations_conflict_rule_check CHECK (((conflict_rule)::text = ANY ((ARRAY['run_alongside'::character varying, 'override'::character varying, 'supplement'::character varying])::text[]))),
    CONSTRAINT playbook_registrations_status_check CHECK (((status)::text = ANY ((ARRAY['draft'::character varying, 'submitted'::character varying, 'under_review'::character varying, 'changes_requested'::character varying, 'approved'::character varying, 'rejected'::character varying])::text[]))),
    CONSTRAINT playbook_registrations_trigger_mode_check CHECK (((trigger_mode)::text = ANY ((ARRAY['stage_change'::character varying, 'on_demand'::character varying, 'scheduled'::character varying])::text[])))
);


--
-- Name: playbook_registrations_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.playbook_registrations_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: playbook_registrations_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.playbook_registrations_id_seq OWNED BY public.playbook_registrations.id;


--
-- Name: playbook_roles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.playbook_roles (
    id integer NOT NULL,
    playbook_id integer NOT NULL,
    role_id integer NOT NULL,
    sort_order integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: playbook_roles_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.playbook_roles_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: playbook_roles_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.playbook_roles_id_seq OWNED BY public.playbook_roles.id;


--
-- Name: playbook_stages; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.playbook_stages (
    id integer NOT NULL,
    org_id integer NOT NULL,
    playbook_id integer NOT NULL,
    key character varying(100) NOT NULL,
    name character varying(255) NOT NULL,
    sort_order integer DEFAULT 0 NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    is_terminal boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: playbook_stages_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.playbook_stages_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: playbook_stages_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.playbook_stages_id_seq OWNED BY public.playbook_stages.id;


--
-- Name: playbook_teams; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.playbook_teams (
    playbook_id integer NOT NULL,
    team_id integer NOT NULL,
    access_level character varying(10) NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT playbook_teams_access_level_check CHECK (((access_level)::text = ANY ((ARRAY['owner'::character varying, 'reader'::character varying])::text[])))
);


--
-- Name: playbook_user_access; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.playbook_user_access (
    playbook_id integer NOT NULL,
    user_id integer NOT NULL,
    access_level character varying(10) NOT NULL,
    reason text,
    expires_at timestamp with time zone,
    set_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT playbook_user_access_access_level_check CHECK (((access_level)::text = ANY ((ARRAY['owner'::character varying, 'reader'::character varying, 'none'::character varying])::text[])))
);


--
-- Name: playbook_versions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.playbook_versions (
    id integer NOT NULL,
    playbook_id integer NOT NULL,
    version_number integer NOT NULL,
    status character varying(20) DEFAULT 'draft'::character varying NOT NULL,
    created_by integer,
    approved_by integer,
    published_at timestamp with time zone,
    archived_at timestamp with time zone,
    change_summary text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT playbook_versions_status_check CHECK (((status)::text = ANY ((ARRAY['draft'::character varying, 'under_review'::character varying, 'live'::character varying, 'archived'::character varying])::text[])))
);


--
-- Name: playbook_versions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.playbook_versions_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: playbook_versions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.playbook_versions_id_seq OWNED BY public.playbook_versions.id;


--
-- Name: playbooks; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.playbooks (
    id integer NOT NULL,
    org_id integer NOT NULL,
    name character varying(255) NOT NULL,
    type character varying(50) DEFAULT 'custom'::character varying NOT NULL,
    description text,
    is_default boolean DEFAULT false NOT NULL,
    content jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    stage_guidance jsonb DEFAULT '{}'::jsonb NOT NULL,
    gate_enforcement text DEFAULT 'advisory'::text NOT NULL,
    entity_type character varying(50),
    enable_straps boolean DEFAULT false NOT NULL,
    enable_ai_actions boolean DEFAULT true NOT NULL,
    track_instances boolean DEFAULT true NOT NULL,
    action_table character varying(50) DEFAULT 'actions'::character varying NOT NULL,
    department character varying(100),
    trigger_mode character varying(20),
    conflict_rule character varying(30),
    eligibility_filter text,
    created_by integer,
    current_version_id integer,
    is_active boolean DEFAULT true NOT NULL,
    archived_at timestamp with time zone,
    archived_by integer,
    archive_reason text,
    replacement_pb_id integer,
    sunset_days integer DEFAULT 7 NOT NULL
);


--
-- Name: playbooks_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.playbooks_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: playbooks_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.playbooks_id_seq OWNED BY public.playbooks.id;


--
-- Name: product_catalog; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.product_catalog (
    id integer NOT NULL,
    org_id integer NOT NULL,
    name character varying(200) NOT NULL,
    sku character varying(80),
    description text,
    product_type character varying(20) DEFAULT 'one_time'::character varying NOT NULL,
    billing_frequency character varying(20),
    fee_type character varying(20),
    list_price numeric(14,2) DEFAULT 0 NOT NULL,
    is_taxable boolean DEFAULT false NOT NULL,
    status character varying(20) DEFAULT 'active'::character varying NOT NULL,
    sort_order integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    group_id integer,
    unit_label character varying(40) DEFAULT NULL::character varying,
    CONSTRAINT product_catalog_billing_frequency_check CHECK (((billing_frequency IS NULL) OR ((billing_frequency)::text = ANY ((ARRAY['monthly'::character varying, 'quarterly'::character varying, 'annual'::character varying, 'multi_year'::character varying])::text[])))),
    CONSTRAINT product_catalog_fee_type_check CHECK (((fee_type IS NULL) OR ((fee_type)::text = ANY ((ARRAY['setup'::character varying, 'license'::character varying, 'service'::character varying])::text[])))),
    CONSTRAINT product_catalog_product_type_check CHECK (((product_type)::text = ANY ((ARRAY['one_time'::character varying, 'recurring'::character varying])::text[]))),
    CONSTRAINT product_catalog_status_check CHECK (((status)::text = ANY ((ARRAY['active'::character varying, 'deprecated'::character varying, 'sunset'::character varying])::text[])))
);


--
-- Name: COLUMN product_catalog.unit_label; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.product_catalog.unit_label IS 'Display unit for quantity, e.g. seats, licenses, hours, GB, users, devices';


--
-- Name: product_catalog_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.product_catalog_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: product_catalog_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.product_catalog_id_seq OWNED BY public.product_catalog.id;


--
-- Name: product_groups; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.product_groups (
    id integer NOT NULL,
    org_id integer NOT NULL,
    parent_id integer,
    name character varying(120) NOT NULL,
    description text,
    level_label character varying(60) DEFAULT 'Category'::character varying NOT NULL,
    sort_order integer DEFAULT 0 NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: product_groups_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.product_groups_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: product_groups_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.product_groups_id_seq OWNED BY public.product_groups.id;


--
-- Name: project_contacts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.project_contacts (
    id integer NOT NULL,
    org_id integer NOT NULL,
    context_type text DEFAULT 'handover'::text NOT NULL,
    context_id integer NOT NULL,
    contact_id integer NOT NULL,
    role text DEFAULT 'other'::text NOT NULL,
    is_primary boolean DEFAULT false NOT NULL,
    notes text,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    side text DEFAULT 'customer'::text NOT NULL,
    CONSTRAINT project_contacts_side_chk CHECK ((side = ANY (ARRAY['customer'::text, 'vendor'::text, 'partner'::text])))
);


--
-- Name: project_contacts_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.project_contacts_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: project_contacts_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.project_contacts_id_seq OWNED BY public.project_contacts.id;


--
-- Name: project_folders; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.project_folders (
    id integer NOT NULL,
    org_id integer NOT NULL,
    handover_id integer NOT NULL,
    provider character varying(50) NOT NULL,
    folder_id text NOT NULL,
    folder_name text,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    is_upload_target boolean DEFAULT false NOT NULL
);


--
-- Name: TABLE project_folders; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.project_folders IS 'Maps a cloud storage folder to a project. Covers subfolders: resolution matches the folder id anywhere in storage_files.folder_path. Mapping a folder does not import its contents — it decides which project a file lands in when someone adds it.';


--
-- Name: COLUMN project_folders.is_upload_target; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.project_folders.is_upload_target IS 'Inbound attachments for this project are written here. Files inherit this folder''s existing sharing, which is what makes the project team able to see them without GoWarm managing permissions.';


--
-- Name: project_folders_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.project_folders_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: project_folders_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.project_folders_id_seq OWNED BY public.project_folders.id;


--
-- Name: project_members; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.project_members (
    id integer NOT NULL,
    org_id integer NOT NULL,
    context_type text DEFAULT 'handover'::text NOT NULL,
    context_id integer NOT NULL,
    user_id integer NOT NULL,
    role_id integer,
    custom_role text,
    status text DEFAULT 'pending'::text NOT NULL,
    requested_by integer,
    reviewed_by integer,
    review_reason text,
    reviewed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    exited_at timestamp with time zone,
    exit_reason text,
    side text DEFAULT 'delivery'::text NOT NULL,
    can_rebaseline boolean DEFAULT false NOT NULL,
    can_manage boolean DEFAULT false NOT NULL,
    CONSTRAINT project_members_exit_shape_chk CHECK ((((status = ANY (ARRAY['declined'::text, 'left'::text])) AND (exited_at IS NOT NULL)) OR ((status <> ALL (ARRAY['declined'::text, 'left'::text])) AND (exited_at IS NULL)))),
    CONSTRAINT project_members_side_chk CHECK ((side = ANY (ARRAY['delivery'::text, 'internal_customer'::text]))),
    CONSTRAINT project_members_status_chk CHECK ((status = ANY (ARRAY['pending'::text, 'approved'::text, 'rejected'::text, 'declined'::text, 'left'::text])))
);


--
-- Name: COLUMN project_members.exited_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.project_members.exited_at IS 'When the member declined or left. NULL for every other status.';


--
-- Name: COLUMN project_members.exit_reason; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.project_members.exit_reason IS 'Optional note from the member on why they declined or left. Distinct from review_reason, which is an admin decision.';


--
-- Name: COLUMN project_members.side; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.project_members.side IS 'delivery = doing the work. internal_customer = the person the work is FOR, who accepts it as done. A column rather than a role name because closure sign-off keys off it, and a role label can be renamed in the config screen.';


--
-- Name: COLUMN project_members.can_manage; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.project_members.can_manage IS 'Grants this member the same per-project authority as the service owner: approve task reviews, change member roles, set review watchers, manage project files. Scoped to this project only — it confers nothing anywhere else in the org. Only meaningful while status = ''approved''.';


--
-- Name: project_members_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.project_members_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: project_members_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.project_members_id_seq OWNED BY public.project_members.id;


--
-- Name: project_play_assignees; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.project_play_assignees (
    id integer NOT NULL,
    instance_id integer NOT NULL,
    user_id integer NOT NULL,
    role_id integer,
    assigned_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE project_play_assignees; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.project_play_assignees IS 'Everyone assigned to a task: who works on it and may log daily work against it. Created empty by 2026_109 and unreachable from any route until 2026_141, which backfilled it and made it authoritative. The task''s owner_user_id ALWAYS has a row here (trg_sync_play_owner_assignee), so reads test this table alone and never owner_user_id. Removing someone is always explicit; changing the owner does not unassign the previous one.';


--
-- Name: project_play_assignees_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.project_play_assignees_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: project_play_assignees_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.project_play_assignees_id_seq OWNED BY public.project_play_assignees.id;


--
-- Name: project_play_instances_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.project_play_instances_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: project_play_instances_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.project_play_instances_id_seq OWNED BY public.project_play_instances.id;


--
-- Name: project_play_status_transitions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.project_play_status_transitions (
    id integer NOT NULL,
    org_id integer NOT NULL,
    handover_id integer NOT NULL,
    project_play_instance_id integer NOT NULL,
    from_status text NOT NULL,
    to_status text NOT NULL,
    target_status text,
    actor_id integer,
    reason text,
    evidence jsonb,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: project_play_status_transitions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.project_play_status_transitions_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: project_play_status_transitions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.project_play_status_transitions_id_seq OWNED BY public.project_play_status_transitions.id;


--
-- Name: project_play_watchers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.project_play_watchers (
    id integer NOT NULL,
    org_id integer NOT NULL,
    handover_id integer NOT NULL,
    user_id integer NOT NULL,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    self_subscribed boolean DEFAULT false NOT NULL,
    play_instance_id integer
);


--
-- Name: COLUMN project_play_watchers.self_subscribed; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.project_play_watchers.self_subscribed IS 'TRUE when the person added themselves rather than being added by a manager. setWatchers() must not delete these rows — the manager did not put them there and cannot see them in the picker. The person removes their own subscription, and removeMember/leaving the project clears it.';


--
-- Name: COLUMN project_play_watchers.play_instance_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.project_play_watchers.play_instance_id IS 'NULL = watching the whole project (every existing row). Set = watching only that one task, and receiving nothing about the rest of the project. Cascades when the task is deleted.';


--
-- Name: project_play_watchers_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.project_play_watchers_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: project_play_watchers_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.project_play_watchers_id_seq OWNED BY public.project_play_watchers.id;


--
-- Name: project_stages; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.project_stages (
    id integer NOT NULL,
    handover_id integer NOT NULL,
    org_id integer NOT NULL,
    key text NOT NULL,
    name text NOT NULL,
    sort_order integer DEFAULT 0 NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    created_by integer,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    source text DEFAULT 'custom'::text NOT NULL,
    gating text DEFAULT 'none'::text NOT NULL,
    CONSTRAINT project_stages_gating_chk CHECK ((gating = ANY (ARRAY['none'::text, 'gates'::text, 'strict'::text]))),
    CONSTRAINT project_stages_key_not_blank CHECK ((btrim(key) <> ''::text)),
    CONSTRAINT project_stages_name_not_blank CHECK ((btrim(name) <> ''::text)),
    CONSTRAINT project_stages_source_chk CHECK ((source = ANY (ARRAY['catalogue'::text, 'custom'::text])))
);


--
-- Name: TABLE project_stages; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.project_stages IS 'Per-project stage definitions. Supplies name + ordering for stage_key values that are not in the project playbook. playbook_stages wins on conflict — see COALESCE in handover.service._getPlays().';


--
-- Name: COLUMN project_stages.source; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.project_stages.source IS 'catalogue = materialized from pipeline_stages at project creation; custom = created directly on this project. Provenance only — it does not affect resolution, because this table is authoritative either way.';


--
-- Name: COLUMN project_stages.gating; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.project_stages.gating IS 'How this stage is locked by earlier stages. none = never locked (default, so existing projects are unaffected). gates = locked while an earlier stage has an incomplete is_gate task. strict = locked while an earlier stage has ANY incomplete task.';


--
-- Name: project_stages_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.project_stages_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: project_stages_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.project_stages_id_seq OWNED BY public.project_stages.id;


--
-- Name: project_tab_viewers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.project_tab_viewers (
    id integer NOT NULL,
    org_id integer NOT NULL,
    handover_id integer NOT NULL,
    tab_key character varying(50) NOT NULL,
    user_id integer NOT NULL,
    created_by integer,
    created_at timestamp with time zone DEFAULT now()
);


--
-- Name: project_tab_viewers_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.project_tab_viewers_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: project_tab_viewers_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.project_tab_viewers_id_seq OWNED BY public.project_tab_viewers.id;


--
-- Name: prompts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.prompts (
    id integer NOT NULL,
    user_id integer,
    key character varying(100) NOT NULL,
    template text NOT NULL,
    is_system boolean DEFAULT false,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    org_id integer NOT NULL
);


--
-- Name: prompts_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.prompts_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: prompts_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.prompts_id_seq OWNED BY public.prompts.id;


--
-- Name: proposals; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.proposals (
    id integer NOT NULL,
    deal_id integer,
    user_id integer,
    version integer DEFAULT 1,
    status character varying(50) DEFAULT 'draft'::character varying,
    pricing_tier character varying(50),
    num_users integer,
    contract_length integer,
    annual_value numeric(12,2),
    implementation_fee numeric(12,2),
    discount_percent numeric(5,2) DEFAULT 0,
    total_value numeric(12,2),
    payment_terms character varying(50),
    sent_at timestamp without time zone,
    viewed_at timestamp without time zone,
    responded_at timestamp without time zone,
    notes text,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    org_id integer NOT NULL
);


--
-- Name: proposals_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.proposals_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: proposals_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.proposals_id_seq OWNED BY public.proposals.id;


--
-- Name: prospect_notes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.prospect_notes (
    id bigint NOT NULL,
    org_id integer NOT NULL,
    prospect_id integer NOT NULL,
    user_id integer NOT NULL,
    body text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT prospect_notes_body_check CHECK (((length(body) >= 1) AND (length(body) <= 5000)))
);


--
-- Name: TABLE prospect_notes; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.prospect_notes IS 'Append-only attributed notes log per prospect (extension side panel). Entries are immutable once written — API is GET+POST only, and trg_prospect_notes_immutable rejects UPDATEs at the DB level. Anyone in the org who can view the prospect may read/append.';


--
-- Name: COLUMN prospect_notes.user_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospect_notes.user_id IS 'Author — the user who wrote the entry. Immutable, like the rest of the row.';


--
-- Name: prospect_notes_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.prospect_notes_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: prospect_notes_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.prospect_notes_id_seq OWNED BY public.prospect_notes.id;


--
-- Name: prospect_phones; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.prospect_phones (
    id bigint NOT NULL,
    org_id integer NOT NULL,
    prospect_id integer NOT NULL,
    phone character varying(64) NOT NULL,
    label character varying(40),
    is_primary boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: prospect_phones_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.prospect_phones_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: prospect_phones_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.prospect_phones_id_seq OWNED BY public.prospect_phones.id;


--
-- Name: prospecting_actions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.prospecting_actions (
    id integer NOT NULL,
    org_id integer NOT NULL,
    user_id integer,
    prospect_id integer,
    title character varying(255) NOT NULL,
    description text,
    action_type character varying(50) NOT NULL,
    channel character varying(50),
    message_subject character varying(500),
    message_body text,
    message_metadata jsonb DEFAULT '{}'::jsonb,
    sequence_step integer,
    scheduled_at timestamp without time zone,
    status character varying(50) DEFAULT 'pending'::character varying NOT NULL,
    priority character varying(20) DEFAULT 'medium'::character varying,
    completed_at timestamp without time zone,
    completed_by integer,
    outcome character varying(100),
    source character varying(50) DEFAULT 'manual'::character varying,
    ai_context text,
    suggested_action text,
    due_date timestamp without time zone,
    snoozed_until timestamp without time zone,
    snooze_reason text,
    snooze_duration character varying(50),
    metadata jsonb DEFAULT '{}'::jsonb,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    strap_id integer,
    playbook_id integer,
    play_id integer,
    playbook_name character varying(255),
    source_rule character varying(80),
    notification_sent_at timestamp with time zone,
    escalated_at timestamp with time zone,
    escalation_tier smallint DEFAULT 0 NOT NULL,
    auto_completed boolean DEFAULT false NOT NULL,
    CONSTRAINT chk_paction_channel CHECK (((channel IS NULL) OR ((channel)::text = ANY (ARRAY['email'::text, 'linkedin'::text, 'phone'::text, 'sms'::text, 'whatsapp'::text, 'general'::text])))),
    CONSTRAINT chk_paction_prospect_required CHECK (((prospect_id IS NOT NULL) OR ((action_type)::text = ANY ((ARRAY['campaign_activation_overdue'::character varying, 'campaign_research_overdue'::character varying])::text[])))),
    CONSTRAINT chk_paction_status CHECK (((status)::text = ANY ((ARRAY['pending'::character varying, 'in_progress'::character varying, 'completed'::character varying, 'skipped'::character varying, 'failed'::character varying, 'snoozed'::character varying])::text[])))
);


--
-- Name: prospecting_actions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.prospecting_actions_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: prospecting_actions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.prospecting_actions_id_seq OWNED BY public.prospecting_actions.id;


--
-- Name: prospecting_activities; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.prospecting_activities (
    id integer NOT NULL,
    prospect_id integer NOT NULL,
    user_id integer,
    activity_type character varying(50) NOT NULL,
    description text,
    metadata jsonb DEFAULT '{}'::jsonb,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    org_id integer NOT NULL
);


--
-- Name: prospecting_activities_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.prospecting_activities_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: prospecting_activities_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.prospecting_activities_id_seq OWNED BY public.prospecting_activities.id;


--
-- Name: prospecting_campaigns; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.prospecting_campaigns (
    id integer NOT NULL,
    org_id integer NOT NULL,
    name text NOT NULL,
    description text,
    solution text,
    playbook_id integer,
    default_sequence_id integer,
    status text DEFAULT 'active'::text NOT NULL,
    goal_qualified integer,
    start_date date,
    end_date date,
    owner_id integer NOT NULL,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    prospecting_config_override jsonb,
    daily_activation_cap integer,
    send_window_start_hour smallint,
    send_window_end_hour smallint,
    send_window_days smallint[],
    send_window_timezone text,
    start_mode text,
    pacing_mode text,
    cadence_minutes integer,
    send_window_start_minute smallint,
    share_weight integer,
    delete_locked boolean DEFAULT false NOT NULL,
    delete_locked_by integer,
    delete_locked_at timestamp with time zone,
    sender_account_ids integer[],
    tracking_opens boolean DEFAULT false NOT NULL,
    tracking_clicks boolean DEFAULT false NOT NULL,
    activity_type character varying(20) DEFAULT 'outreach'::character varying NOT NULL,
    stop_on_reply boolean DEFAULT true NOT NULL,
    sending_paused boolean DEFAULT false NOT NULL,
    client_id integer,
    CONSTRAINT chk_daily_activation_cap CHECK (((daily_activation_cap IS NULL) OR (daily_activation_cap > 0))),
    CONSTRAINT chk_pc_activity_type CHECK (((activity_type)::text = ANY ((ARRAY['outreach'::character varying, 'field_event'::character varying, 'digital'::character varying, 'discovery'::character varying])::text[]))),
    CONSTRAINT chk_pc_cadence_minutes CHECK (((cadence_minutes IS NULL) OR ((cadence_minutes >= 1) AND (cadence_minutes <= 240)))),
    CONSTRAINT chk_pc_pacing_mode CHECK (((pacing_mode IS NULL) OR (pacing_mode = ANY (ARRAY['cadence'::text, 'spread'::text])))),
    CONSTRAINT chk_pc_share_weight CHECK (((share_weight IS NULL) OR ((share_weight >= 0) AND (share_weight <= 100)))),
    CONSTRAINT chk_pc_start_minute CHECK (((send_window_start_minute IS NULL) OR ((send_window_start_minute >= 0) AND (send_window_start_minute <= 59)))),
    CONSTRAINT chk_pc_start_mode CHECK (((start_mode IS NULL) OR (start_mode = ANY (ARRAY['on_activate'::text, 'fixed'::text, 'fixed_or_now'::text])))),
    CONSTRAINT chk_send_window_end_hour CHECK (((send_window_end_hour IS NULL) OR ((send_window_end_hour >= 0) AND (send_window_end_hour <= 24)))),
    CONSTRAINT chk_send_window_start_hour CHECK (((send_window_start_hour IS NULL) OR ((send_window_start_hour >= 0) AND (send_window_start_hour <= 23)))),
    CONSTRAINT prospecting_campaigns_status_chk CHECK ((status = ANY (ARRAY['active'::text, 'paused'::text, 'completed'::text, 'archived'::text])))
);


--
-- Name: COLUMN prospecting_campaigns.tracking_clicks; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospecting_campaigns.tracking_clicks IS 'Per-campaign click-tracking toggle (Phase 7, default OFF). Written ONLY via PUT /api/tracking-domains/campaign/:id/toggles — isolated from the config-override replace semantics.';


--
-- Name: COLUMN prospecting_campaigns.activity_type; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospecting_campaigns.activity_type IS 'Campaign purpose (D16): outreach | field_event | digital | discovery. Metadata only — signal-based targeting is activity-agnostic; this drives which Execution fields the staged New Campaign shows (playbook/sequence/schedule are outreach-only). Existing rows default to outreach.';


--
-- Name: COLUMN prospecting_campaigns.stop_on_reply; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospecting_campaigns.stop_on_reply IS 'When true (default), an inbound reply (email or LinkedIn) stops active sequence enrollments for prospects in this campaign. Opt-out per campaign.';


--
-- Name: COLUMN prospecting_campaigns.sending_paused; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospecting_campaigns.sending_paused IS 'Operational brake. When true, SequenceStepFirer neither fires due steps nor materializes new scheduled rows for enrollments in this campaign; enrollment status is untouched so clearing the flag resumes immediately. Independent of the lifecycle status column.';


--
-- Name: COLUMN prospecting_campaigns.client_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospecting_campaigns.client_id IS 'Agency module: the client this campaign runs for. NULL = ordinary campaign. Prospects placed into a client campaign inherit client_id (set-if-null) via trg_prospects_inherit_campaign_client — see 2026_52_campaign_client_scoping.sql.';


--
-- Name: prospecting_campaigns_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.prospecting_campaigns_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: prospecting_campaigns_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.prospecting_campaigns_id_seq OWNED BY public.prospecting_campaigns.id;


--
-- Name: prospecting_edit_grants; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.prospecting_edit_grants (
    id integer NOT NULL,
    org_id integer NOT NULL,
    owner_id integer NOT NULL,
    manager_id integer NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: prospecting_edit_grants_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.prospecting_edit_grants_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: prospecting_edit_grants_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.prospecting_edit_grants_id_seq OWNED BY public.prospecting_edit_grants.id;


--
-- Name: prospecting_insights; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.prospecting_insights (
    id bigint NOT NULL,
    org_id integer NOT NULL,
    metric character varying(50) NOT NULL,
    cause_code character varying(40) NOT NULL,
    segment jsonb DEFAULT '{}'::jsonb NOT NULL,
    segment_hash character varying(32) NOT NULL,
    current_window_start date NOT NULL,
    current_window_end date NOT NULL,
    baseline_window_start date NOT NULL,
    baseline_window_end date NOT NULL,
    observed numeric NOT NULL,
    baseline numeric NOT NULL,
    observed_n integer DEFAULT 0 NOT NULL,
    baseline_n integer DEFAULT 0 NOT NULL,
    delta_rel numeric,
    headline text NOT NULL,
    hypothesis text,
    impact_estimate text,
    recommended_action text,
    evidence jsonb DEFAULT '{}'::jsonb NOT NULL,
    status character varying(20) DEFAULT 'new'::character varying NOT NULL,
    first_detected_at timestamp with time zone DEFAULT now() NOT NULL,
    last_seen_at timestamp with time zone DEFAULT now() NOT NULL,
    acknowledged_at timestamp with time zone,
    acknowledged_by integer,
    resolved_at timestamp with time zone,
    CONSTRAINT chk_pi_cause CHECK (((cause_code)::text = ANY ((ARRAY['list_targeting'::character varying, 'deliverability_sender'::character varying, 'deliverability_domain'::character varying, 'message_step'::character varying, 'timing_cadence'::character varying, 'rep_execution'::character varying, 'capacity_volume'::character varying, 'list_exhaustion'::character varying, 'mixed_confounded'::character varying])::text[]))),
    CONSTRAINT chk_pi_status CHECK (((status)::text = ANY ((ARRAY['new'::character varying, 'acknowledged'::character varying, 'resolved'::character varying])::text[])))
);


--
-- Name: TABLE prospecting_insights; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.prospecting_insights IS 'Aggregate diagnostic findings for the outbound motion, written nightly by OutboundInsightEngine from prospecting_metric_daily. Full lineage per row; evidence arrays are the drill-down. Upsert key (org_id, metric, cause_code, segment_hash); auto-resolves when the condition clears. See docs/INSIGHTS_WBR_DESIGN.md Phase 3.';


--
-- Name: COLUMN prospecting_insights.evidence; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospecting_insights.evidence IS 'Drill-down payload: sampled raw-row IDs (step_log_ids, prospect_ids, delivery_event_ids — capped at 50 each) plus the per-segment breakdown table shown at drill level 2. IDs are samples from the current window matching the segment, not exhaustive.';


--
-- Name: prospecting_insights_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.prospecting_insights_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: prospecting_insights_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.prospecting_insights_id_seq OWNED BY public.prospecting_insights.id;


--
-- Name: prospecting_metric_daily; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.prospecting_metric_daily (
    id bigint NOT NULL,
    org_id integer NOT NULL,
    metric_date date NOT NULL,
    campaign_id integer DEFAULT 0 NOT NULL,
    sequence_id integer DEFAULT 0 NOT NULL,
    sequence_step_id integer DEFAULT 0 NOT NULL,
    channel character varying(50) DEFAULT 'none'::character varying NOT NULL,
    sender_account_id integer DEFAULT 0 NOT NULL,
    owner_id integer DEFAULT 0 NOT NULL,
    fit_band character varying(20) DEFAULT 'unknown'::character varying NOT NULL,
    enrolled integer DEFAULT 0 NOT NULL,
    sent integer DEFAULT 0 NOT NULL,
    failed integer DEFAULT 0 NOT NULL,
    replied_steps integer DEFAULT 0 NOT NULL,
    replies integer DEFAULT 0 NOT NULL,
    ooo_replies integer DEFAULT 0 NOT NULL,
    connections_sent integer DEFAULT 0 NOT NULL,
    connections_accepted integer DEFAULT 0 NOT NULL,
    calls_logged integer DEFAULT 0 NOT NULL,
    meetings_booked integer DEFAULT 0 NOT NULL,
    qualified integer DEFAULT 0 NOT NULL,
    converted integer DEFAULT 0 NOT NULL,
    prospects_added integer DEFAULT 0 NOT NULL,
    tasks_overdue integer DEFAULT 0 NOT NULL,
    computed_at timestamp with time zone DEFAULT now() NOT NULL,
    bounces_hard integer DEFAULT 0 NOT NULL,
    bounces_soft integer DEFAULT 0 NOT NULL,
    blocks integer DEFAULT 0 NOT NULL,
    opens integer DEFAULT 0 NOT NULL,
    clicks integer DEFAULT 0 NOT NULL,
    variant_key text DEFAULT '-'::text NOT NULL
);


--
-- Name: TABLE prospecting_metric_daily; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.prospecting_metric_daily IS 'Daily-grain raw-count snapshot of the outbound motion. Written nightly by MetricSnapshotService (trailing 7 org-local days, DELETE+INSERT). Feeds WBR frames and OutboundInsightEngine. Rates are NEVER stored here — always recomputed from summed counts. See docs/INSIGHTS_WBR_DESIGN.md.';


--
-- Name: COLUMN prospecting_metric_daily.metric_date; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospecting_metric_daily.metric_date IS 'Org-local calendar date (org timezone from organizations.settings->calendar->>timezone), not UTC.';


--
-- Name: COLUMN prospecting_metric_daily.campaign_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospecting_metric_daily.campaign_id IS '0 = unattributed (prospects.campaign_id IS NULL). Never NULL — sentinel keeps the unique grain sound.';


--
-- Name: COLUMN prospecting_metric_daily.replied_steps; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospecting_metric_daily.replied_steps IS 'Step logs whose status reached ''replied''. Subset of sent. team-overview parity: its "sent" = this table''s (sent - replied_steps); its "replied" = replied_steps.';


--
-- Name: COLUMN prospecting_metric_daily.replies; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospecting_metric_daily.replies IS 'Replies counted on the date RECEIVED (period-based reply attribution, D18). Reply rate for a period = SUM(replies)/SUM(sent) over that period — not a per-send cohort rate.';


--
-- Name: COLUMN prospecting_metric_daily.tasks_overdue; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospecting_metric_daily.tasks_overdue IS 'Point-in-time gauge: open prospecting_actions past due as of the nightly run. Only written for the current org-local date; zero for historical dates.';


--
-- Name: COLUMN prospecting_metric_daily.bounces_hard; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospecting_metric_daily.bounces_hard IS 'email_delivery_events hard_bounce, by detected date. Bounce rate for a period = SUM(bounces_hard + bounces_soft + blocks) / SUM(sent) over that period.';


--
-- Name: COLUMN prospecting_metric_daily.opens; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospecting_metric_daily.opens IS 'Human-classified (is_bot=false) opens by occurred date. UNIQUE per (step_log, day) — repeat opens of the same send on the same day count once. Directional metric (Apple MPP inflation).';


--
-- Name: COLUMN prospecting_metric_daily.variant_key; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospecting_metric_daily.variant_key IS '''-'' = unattributed (no enrollment join, or enrollment not in a test). Never NULL — sentinel keeps the unique grain sound, matching campaign_id=0 / fit_band=''unknown''.';


--
-- Name: prospecting_metric_daily_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.prospecting_metric_daily_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: prospecting_metric_daily_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.prospecting_metric_daily_id_seq OWNED BY public.prospecting_metric_daily.id;


--
-- Name: prospecting_sender_accounts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.prospecting_sender_accounts (
    id integer NOT NULL,
    org_id integer NOT NULL,
    user_id integer,
    provider character varying(20) NOT NULL,
    email character varying(255) NOT NULL,
    label character varying(100),
    access_token text NOT NULL,
    refresh_token text,
    expires_at timestamp with time zone,
    account_data jsonb DEFAULT '{}'::jsonb NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    daily_limit integer,
    min_delay_minutes integer,
    emails_sent_today integer DEFAULT 0 NOT NULL,
    last_reset_at date DEFAULT CURRENT_DATE NOT NULL,
    last_sent_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    display_name text,
    signature text,
    client_id integer,
    linkedin_signature text,
    CONSTRAINT chk_psa_owner CHECK ((((user_id IS NOT NULL) AND (client_id IS NULL)) OR ((user_id IS NULL) AND (client_id IS NOT NULL)))),
    CONSTRAINT prospecting_sender_accounts_daily_limit_check CHECK (((daily_limit IS NULL) OR (daily_limit > 0))),
    CONSTRAINT prospecting_sender_accounts_emails_sent_today_check CHECK ((emails_sent_today >= 0)),
    CONSTRAINT prospecting_sender_accounts_min_delay_minutes_check CHECK (((min_delay_minutes IS NULL) OR (min_delay_minutes >= 0))),
    CONSTRAINT prospecting_sender_accounts_provider_check CHECK (((provider)::text = ANY ((ARRAY['gmail'::character varying, 'outlook'::character varying])::text[])))
);


--
-- Name: COLUMN prospecting_sender_accounts.display_name; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospecting_sender_accounts.display_name IS 'Human-readable sender name shown in the From / sign-off, e.g. "Jane Smith"';


--
-- Name: COLUMN prospecting_sender_accounts.signature; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospecting_sender_accounts.signature IS 'Plain-text (or light HTML) email signature appended to every outbound draft/send';


--
-- Name: prospecting_sender_accounts_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.prospecting_sender_accounts_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: prospecting_sender_accounts_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.prospecting_sender_accounts_id_seq OWNED BY public.prospecting_sender_accounts.id;


--
-- Name: prospects; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.prospects (
    id integer NOT NULL,
    org_id integer NOT NULL,
    owner_id integer NOT NULL,
    first_name character varying(100) NOT NULL,
    last_name character varying(100) NOT NULL,
    email character varying(255),
    phone character varying(50),
    linkedin_url character varying(500),
    title character varying(255),
    location character varying(255),
    company_name character varying(255),
    company_domain character varying(255),
    company_size character varying(50),
    company_industry character varying(100),
    account_id integer,
    contact_id integer,
    deal_id integer,
    stage character varying(50) DEFAULT 'target'::character varying NOT NULL,
    stage_changed_at timestamp without time zone,
    revisit_disposition text,
    revisit_date date,
    playbook_id integer,
    source character varying(100),
    icp_score integer,
    icp_signals jsonb DEFAULT '{}'::jsonb,
    last_outreach_at timestamp without time zone,
    last_response_at timestamp without time zone,
    outreach_count integer DEFAULT 0,
    response_count integer DEFAULT 0,
    current_sequence_step integer DEFAULT 0,
    preferred_channel character varying(50),
    channel_data jsonb DEFAULT '{}'::jsonb,
    research_notes text,
    tags jsonb DEFAULT '[]'::jsonb,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    deleted_at timestamp without time zone,
    research_meta jsonb DEFAULT '{}'::jsonb,
    client_id integer,
    linkedin_headline text,
    external_refs jsonb DEFAULT '{}'::jsonb NOT NULL,
    disqualified_reason_code character varying(30),
    linkedin_about text,
    linkedin_activity jsonb DEFAULT '[]'::jsonb NOT NULL,
    linkedin_enrichment_meta jsonb DEFAULT '{}'::jsonb NOT NULL,
    campaign_id integer,
    member_urn text,
    created_by integer NOT NULL,
    sales_profile_id text,
    sales_auth_type text,
    sales_auth_token text,
    sales_captured_identity text,
    research_status character varying(20),
    research_flag_source character varying(20),
    research_flagged_by integer,
    research_flagged_at timestamp without time zone,
    research_attempts integer DEFAULT 0 NOT NULL,
    research_next_attempt_at timestamp without time zone,
    research_started_at timestamp without time zone,
    research_completed_at timestamp without time zone,
    research_last_error text,
    research_fit jsonb,
    research_review_outcome character varying(20),
    research_review_reason text,
    research_reviewed_by integer,
    research_reviewed_at timestamp without time zone,
    created_via character varying(20) DEFAULT 'human'::character varying NOT NULL,
    CONSTRAINT chk_prospect_created_via CHECK (((created_via)::text = ANY ((ARRAY['human'::character varying, 'agent'::character varying, 'system'::character varying])::text[]))),
    CONSTRAINT chk_prospect_research_flag_source CHECK (((research_flag_source IS NULL) OR ((research_flag_source)::text = ANY ((ARRAY['intake'::character varying, 'extension'::character varying, 'manual'::character varying, 'agent'::character varying])::text[])))),
    CONSTRAINT chk_prospect_research_review_outcome CHECK (((research_review_outcome IS NULL) OR ((research_review_outcome)::text = ANY ((ARRAY['approved'::character varying, 'rejected'::character varying])::text[])))),
    CONSTRAINT chk_prospect_research_status CHECK (((research_status IS NULL) OR ((research_status)::text = ANY ((ARRAY['queued'::character varying, 'researching'::character varying, 'ready_for_review'::character varying, 'failed'::character varying, 'reviewed'::character varying])::text[])))),
    CONSTRAINT chk_prospect_revisit_disposition CHECK (((revisit_disposition IS NULL) OR (revisit_disposition = ANY (ARRAY['kill'::text, 'long_term'::text, 'unable_to_decide'::text]))))
);


--
-- Name: COLUMN prospects.research_meta; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospects.research_meta IS 'Metadata about the AI generation: provider, model, prompt_id, prompt_source, account_research_used, generated_by_user_id, generated_at, confidence.';


--
-- Name: COLUMN prospects.linkedin_headline; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospects.linkedin_headline IS 'Free-text headline shown on the prospect''s LinkedIn profile. Distinct from title (job title). Populated by the Chrome extension.';


--
-- Name: COLUMN prospects.member_urn; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospects.member_urn IS 'Stable LinkedIn fsd_profile URN (urn:li:fsd_profile:…). Captured by the Chrome extension, owner-bound to the profile slug. Preferred over linkedin_url for auto-send targeting and capture-time dedup (slug-change resilient). Nullable, non-unique by design.';


--
-- Name: COLUMN prospects.sales_profile_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospects.sales_profile_id IS 'Stable LinkedIn Sales Navigator fs_salesProfile id (the opaque token in urn:li:fs_salesProfile:(<id>,…)). Captured by the Chrome extension from Sales-Nav lists/searches/profiles. The only durable identity a Sales-Nav list row carries. Used for capture-time dedup (member_urn → sales_profile_id → slug). Nullable, non-unique, set only when empty (never overwritten).';


--
-- Name: COLUMN prospects.sales_auth_type; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospects.sales_auth_type IS 'Sales-Nav fs_salesProfile authType (e.g. NAME_SEARCH), 2nd element of the resolve triple. With sales_profile_id + sales_auth_token, lets the background resolver rebuild the salesApiProfiles request URL. Nullable/additive.';


--
-- Name: COLUMN prospects.sales_auth_token; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospects.sales_auth_token IS 'Sales-Nav fs_salesProfile authToken (e.g. lORL), 3rd element of the triple. Validated durable across same-account logout/login. Nullable/additive.';


--
-- Name: COLUMN prospects.sales_captured_identity; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.prospects.sales_captured_identity IS 'The LinkedIn identity (from salesApiPrimaryIdentity) whose session captured this row. The resolver only replays the triple under the SAME logged-in account; a mismatch is skipped (avoids cross-session 403). Nullable/additive.';


--
-- Name: prospects_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.prospects_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: prospects_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.prospects_id_seq OWNED BY public.prospects.id;


--
-- Name: push_subscriptions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.push_subscriptions (
    id integer NOT NULL,
    org_id integer NOT NULL,
    user_id integer NOT NULL,
    endpoint text NOT NULL,
    p256dh text NOT NULL,
    auth text NOT NULL,
    user_agent text,
    failure_count integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    last_used_at timestamp with time zone
);


--
-- Name: push_subscriptions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.push_subscriptions_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: push_subscriptions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.push_subscriptions_id_seq OWNED BY public.push_subscriptions.id;


--
-- Name: rule_violations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rule_violations (
    id integer NOT NULL,
    rule_id integer NOT NULL,
    execution_id integer,
    entity_id integer NOT NULL,
    entity_type character varying(20) NOT NULL,
    detected_at timestamp with time zone DEFAULT now() NOT NULL,
    resolved_at timestamp with time zone,
    metadata jsonb DEFAULT '{}'::jsonb NOT NULL
);


--
-- Name: rule_violations_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.rule_violations_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: rule_violations_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.rule_violations_id_seq OWNED BY public.rule_violations.id;


--
-- Name: sales_handover_commitment_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sales_handover_commitment_events (
    id integer NOT NULL,
    commitment_id integer NOT NULL,
    org_id integer NOT NULL,
    event_type character varying(30) NOT NULL,
    detail text,
    from_status character varying(20),
    to_status character varying(20),
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: sales_handover_commitment_events_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.sales_handover_commitment_events_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sales_handover_commitment_events_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.sales_handover_commitment_events_id_seq OWNED BY public.sales_handover_commitment_events.id;


--
-- Name: sales_handover_commitments_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.sales_handover_commitments_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sales_handover_commitments_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.sales_handover_commitments_id_seq OWNED BY public.sales_handover_commitments.id;


--
-- Name: sales_handover_plays; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sales_handover_plays (
    id integer NOT NULL,
    handover_id integer NOT NULL,
    play_instance_id integer NOT NULL,
    org_id integer NOT NULL,
    completed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE sales_handover_plays; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.sales_handover_plays IS 'Join between a sales_handover and the deal_play_instances created by the handover_s2i playbook for that deal. The handover form reads its section list from here. completed_at is kept in sync with deal_play_instances.completed_at for efficient gate checking without a join.';


--
-- Name: sales_handover_plays_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.sales_handover_plays_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sales_handover_plays_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.sales_handover_plays_id_seq OWNED BY public.sales_handover_plays.id;


--
-- Name: sales_handovers_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.sales_handovers_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sales_handovers_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.sales_handovers_id_seq OWNED BY public.sales_handovers.id;


--
-- Name: sequence_enrollments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sequence_enrollments (
    id integer NOT NULL,
    org_id integer NOT NULL,
    sequence_id integer NOT NULL,
    prospect_id integer NOT NULL,
    enrolled_by integer NOT NULL,
    status character varying(50) DEFAULT 'active'::character varying NOT NULL,
    current_step integer DEFAULT 1 NOT NULL,
    next_step_due timestamp with time zone,
    enrolled_at timestamp with time zone DEFAULT now() NOT NULL,
    completed_at timestamp with time zone,
    stopped_at timestamp with time zone,
    stop_reason character varying(100),
    personalised_steps jsonb DEFAULT '{}'::jsonb,
    current_step_id integer,
    current_step_channel character varying(50),
    steps_snapshot jsonb,
    variant_key text,
    experiment_id integer,
    pinned_sender_account_id integer,
    thread_conversation_id text,
    thread_root_subject text,
    thread_last_message_id text,
    thread_references text,
    CONSTRAINT chk_se_arm_has_experiment CHECK (((variant_key IS NULL) = (experiment_id IS NULL))),
    CONSTRAINT chk_se_variant_key CHECK (((variant_key IS NULL) OR (variant_key ~ '^[A-Z]$'::text)))
);


--
-- Name: COLUMN sequence_enrollments.variant_key; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequence_enrollments.variant_key IS 'A/B arm, sticky for the life of the enrollment. NULL = not in a test (or enrolled before the sequence had variants). Assigned by ExperimentAssigner as a pure hash of (sequence_id, prospect_id) — never Math.random().';


--
-- Name: COLUMN sequence_enrollments.experiment_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequence_enrollments.experiment_id IS 'The experiment this enrollment was randomised into. Together with variant_key it resolves the arm copy for life. NULL iff variant_key is NULL (chk_se_arm_has_experiment).';


--
-- Name: COLUMN sequence_enrollments.pinned_sender_account_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequence_enrollments.pinned_sender_account_id IS 'The prospecting_sender_accounts.id this enrollment is pinned to once its first email sends (threading or pin_sender). NULL until the first email; after that the firer restricts the sender pool to this id. Soft reference — app logic owns integrity.';


--
-- Name: COLUMN sequence_enrollments.thread_conversation_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequence_enrollments.thread_conversation_id IS 'Immutable thread anchor stamped at the first email: Gmail threadId / Outlook conversationId. Passed to the provider on every subsequent email step so it nests in the same server-side thread.';


--
-- Name: COLUMN sequence_enrollments.thread_root_subject; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequence_enrollments.thread_root_subject IS 'Subject of the enrollment''s first email. Reused (optionally Re:-prefixed per sequences.thread_subject_mode) on all later email steps so the thread stays coherent.';


--
-- Name: COLUMN sequence_enrollments.thread_last_message_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequence_enrollments.thread_last_message_id IS 'RFC822 Message-ID of the most recent email sent for this enrollment. Set as In-Reply-To on the next email step.';


--
-- Name: COLUMN sequence_enrollments.thread_references; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequence_enrollments.thread_references IS 'Accumulated RFC822 References chain (space-separated Message-IDs, root first). Grows one id per email step; sent as the References header so non-provider recipient clients also thread correctly.';


--
-- Name: sequence_enrollments_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.sequence_enrollments_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sequence_enrollments_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.sequence_enrollments_id_seq OWNED BY public.sequence_enrollments.id;


--
-- Name: sequence_experiments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sequence_experiments (
    id integer NOT NULL,
    org_id integer NOT NULL,
    sequence_id integer NOT NULL,
    name text,
    hypothesis text,
    status text DEFAULT 'running'::text NOT NULL,
    started_at timestamp with time zone DEFAULT now() NOT NULL,
    concluded_at timestamp with time zone,
    winning_variant_key text,
    conclusion_note text,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_sexp_closed CHECK ((((status = 'running'::text) AND (concluded_at IS NULL)) OR ((status <> 'running'::text) AND (concluded_at IS NOT NULL)))),
    CONSTRAINT chk_sexp_status CHECK ((status = ANY (ARRAY['running'::text, 'concluded'::text, 'abandoned'::text]))),
    CONSTRAINT chk_sexp_winner CHECK (((winning_variant_key IS NULL) OR (winning_variant_key ~ '^[A-Z]$'::text)))
);


--
-- Name: TABLE sequence_experiments; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.sequence_experiments IS 'One A/B experiment over one sequence. At most one running at a time (uq_sexp_one_running). Concluding does NOT delete arms: in-flight enrollments keep reading their experiment''s copy until they finish, because switching treatment mid-cadence would corrupt both the prospect experience and the result.';


--
-- Name: COLUMN sequence_experiments.winning_variant_key; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequence_experiments.winning_variant_key IS 'Set at conclude time. Purely a record — promoting the winner into sequence_steps is a separate, explicit action (POST /:id/experiments/:expId/conclude with promoteWinner: true).';


--
-- Name: sequence_experiments_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.sequence_experiments_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sequence_experiments_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.sequence_experiments_id_seq OWNED BY public.sequence_experiments.id;


--
-- Name: sequence_step_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sequence_step_logs (
    id integer NOT NULL,
    org_id integer NOT NULL,
    enrollment_id integer NOT NULL,
    sequence_step_id integer NOT NULL,
    prospect_id integer NOT NULL,
    channel character varying(50) NOT NULL,
    status character varying(50) DEFAULT 'sent'::character varying NOT NULL,
    subject text,
    body text,
    error_message text,
    fired_at timestamp with time zone DEFAULT now(),
    email_id integer,
    scheduled_send_at timestamp with time zone,
    personalize_sources jsonb,
    approved_at timestamp with time zone,
    approved_by integer,
    claimed_by_seat text,
    lease_expires_at timestamp with time zone,
    sender_account_id integer,
    step_intent text,
    CONSTRAINT sequence_step_logs_status_check CHECK (((status)::text = ANY ((ARRAY['draft'::character varying, 'sent'::character varying, 'completed'::character varying, 'replied'::character varying, 'skipped'::character varying, 'active'::character varying, 'failed'::character varying, 'scheduled'::character varying, 'sending'::character varying, 'superseded_duplicate'::character varying])::text[])))
);


--
-- Name: COLUMN sequence_step_logs.approved_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequence_step_logs.approved_at IS 'When a rep approved this draft for paced sending (draft -> scheduled). NULL for auto-send rows.';


--
-- Name: COLUMN sequence_step_logs.approved_by; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequence_step_logs.approved_by IS 'users.id of the rep who approved the draft for paced sending. NULL for auto-send rows.';


--
-- Name: COLUMN sequence_step_logs.claimed_by_seat; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequence_step_logs.claimed_by_seat IS 'LinkedIn public_identifier (user_linkedin_seats) that leased this row for auto-send. NULL for email/manual rows.';


--
-- Name: COLUMN sequence_step_logs.lease_expires_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequence_step_logs.lease_expires_at IS 'When a sending-status LinkedIn auto-send lease expires and may be reclaimed to scheduled. NULL when not leased.';


--
-- Name: sequence_step_logs_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.sequence_step_logs_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sequence_step_logs_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.sequence_step_logs_id_seq OWNED BY public.sequence_step_logs.id;


--
-- Name: sequence_step_variants; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sequence_step_variants (
    id integer NOT NULL,
    org_id integer NOT NULL,
    sequence_step_id integer NOT NULL,
    variant_key text NOT NULL,
    subject_template text,
    body_template text,
    task_note text,
    personalize_config jsonb,
    weight integer DEFAULT 50 NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    experiment_id integer NOT NULL,
    CONSTRAINT chk_ssv_key CHECK ((variant_key ~ '^[A-Z]$'::text)),
    CONSTRAINT chk_ssv_status CHECK ((status = ANY (ARRAY['active'::text, 'paused'::text, 'concluded'::text]))),
    CONSTRAINT chk_ssv_weight CHECK (((weight >= 0) AND (weight <= 100)))
);


--
-- Name: TABLE sequence_step_variants; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.sequence_step_variants IS 'Step-level A/B copy. A step is varied iff it has >=2 active rows here. Arm keys are sequence-wide: an enrollment assigned B gets B copy on every varied step. Precedence at send: personalised_steps -> steps_snapshot -> variant -> base sequence_steps.';


--
-- Name: COLUMN sequence_step_variants.task_note; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequence_step_variants.task_note IS 'Present for model uniformity. Never written in v1 — call/task steps are not variable (task_note is an instruction to a rep, not content sent to a prospect).';


--
-- Name: COLUMN sequence_step_variants.weight; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequence_step_variants.weight IS 'Relative split weight, 0-100. Read from the LOWEST step_order varied step only — all varied steps in a sequence must declare the same arm set (enforced in routes/sequence-variants.routes.js).';


--
-- Name: COLUMN sequence_step_variants.experiment_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequence_step_variants.experiment_id IS 'Scopes the arm. The send-time overlay matches (experiment_id, sequence_step_id, variant_key) — never variant_key alone, or a second test would rewrite the copy of enrollments still in flight from the first.';


--
-- Name: sequence_step_variants_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.sequence_step_variants_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sequence_step_variants_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.sequence_step_variants_id_seq OWNED BY public.sequence_step_variants.id;


--
-- Name: sequence_steps; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sequence_steps (
    id integer NOT NULL,
    sequence_id integer NOT NULL,
    org_id integer NOT NULL,
    step_order integer NOT NULL,
    channel character varying(50) NOT NULL,
    delay_days integer DEFAULT 0 NOT NULL,
    subject_template text,
    body_template text,
    task_note text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    require_approval boolean,
    personalize_config jsonb,
    step_intent text,
    delay_hours integer DEFAULT 0 NOT NULL,
    include_signature boolean DEFAULT true NOT NULL,
    CONSTRAINT sequence_steps_delay_hours_chk CHECK (((delay_hours >= 0) AND (delay_hours <= 23)))
);


--
-- Name: COLUMN sequence_steps.step_intent; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequence_steps.step_intent IS 'Optional override for personalization dispatcher. NULL = auto-infer. Email intents: first_touch, follow_up, breakup. LinkedIn intents: connection_request, post_accept_message, nurture_dm.';


--
-- Name: COLUMN sequence_steps.delay_hours; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequence_steps.delay_hours IS 'Sub-day delay (0-23h) added to delay_days. Effective delay = delay_days*24 + delay_hours hours from the previous step. Hours > 0 on a manual channel (linkedin/task/call) bypasses the manualReleaseHour snap: the step is eligible from prev + delay, clamped forward only across disallowed send-window days.';


--
-- Name: COLUMN sequence_steps.include_signature; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequence_steps.include_signature IS 'When false, the sender signature is NOT appended to this step''s outbound email. Default true preserves pre-2026_74 behaviour. Read as (include_signature !== false) so jsonb step snapshots taken before this column existed continue to include the signature.';


--
-- Name: sequence_steps_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.sequence_steps_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sequence_steps_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.sequence_steps_id_seq OWNED BY public.sequence_steps.id;


--
-- Name: sequences; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sequences (
    id integer NOT NULL,
    org_id integer NOT NULL,
    name character varying(255) NOT NULL,
    description text,
    status character varying(50) DEFAULT 'active'::character varying NOT NULL,
    created_by integer NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    require_approval boolean DEFAULT true NOT NULL,
    client_id integer,
    personalize_config_default jsonb,
    ai_enabled boolean DEFAULT false NOT NULL,
    visibility text DEFAULT 'shared'::text NOT NULL,
    allow_manager_edit boolean DEFAULT false NOT NULL,
    stop_on_connection_accept boolean DEFAULT false NOT NULL,
    ab_max_varied_steps integer,
    thread_replies boolean DEFAULT false NOT NULL,
    pin_sender boolean DEFAULT false NOT NULL,
    thread_subject_mode text DEFAULT 'keep'::text NOT NULL,
    thread_failover_mode text DEFAULT 'defer'::text NOT NULL,
    body_format text DEFAULT 'html'::text NOT NULL,
    CONSTRAINT chk_seq_ab_max_varied CHECK (((ab_max_varied_steps IS NULL) OR ((ab_max_varied_steps >= 1) AND (ab_max_varied_steps <= 10)))),
    CONSTRAINT chk_seq_thread_failover_mode CHECK ((thread_failover_mode = ANY (ARRAY['defer'::text, 'break'::text]))),
    CONSTRAINT chk_seq_thread_subject_mode CHECK ((thread_subject_mode = ANY (ARRAY['keep'::text, 're'::text]))),
    CONSTRAINT sequences_body_format_check CHECK ((body_format = ANY (ARRAY['html'::text, 'plain'::text]))),
    CONSTRAINT sequences_visibility_chk CHECK ((visibility = ANY (ARRAY['shared'::text, 'private'::text])))
);


--
-- Name: COLUMN sequences.client_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequences.client_id IS 'RESERVED — not read or written by any code path as of 2026_53. Per-client sequence attribution is DERIVED via enrollments → prospects.client_id (see GET /clients/all/sequences). Kept for a possible future client-private sequence-template feature; do not assume it is populated.';


--
-- Name: COLUMN sequences.ai_enabled; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequences.ai_enabled IS 'Whether this sequence uses AI personalization. Drives the builder master toggle, the campaign drawer''s AI-config visibility, and the default runSkill for preview/bulk-activate. When FALSE, steps send their templates verbatim and no skill is called.';


--
-- Name: COLUMN sequences.stop_on_connection_accept; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequences.stop_on_connection_accept IS 'When true, the firer stops active enrollments (status=connected, stop_reason=connection_accepted) once the prospect''s LinkedIn connection is accepted after enrollment, and skips their pending step-log rows. Default false — opt-in per sequence from the builder UI.';


--
-- Name: COLUMN sequences.ab_max_varied_steps; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequences.ab_max_varied_steps IS 'Per-sequence override for the max number of steps that may carry active variants. NULL = fall back to org settings->prospecting_config->>ab_max_varied_steps, which itself defaults to 1. Raising this above 1 means a reply is no longer attributable to a single step — you are testing the whole arm.';


--
-- Name: COLUMN sequences.thread_replies; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequences.thread_replies IS 'When true, email steps after the first are sent as replies into the enrollment''s first-email thread (subject reused, In-Reply-To/References carried). Forces sender pinning on. Opt-in per sequence; default false = today''s standalone sends.';


--
-- Name: COLUMN sequences.pin_sender; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequences.pin_sender IS 'Standalone "pin to one mailbox, stop rotation" toggle. Independent of threading, but threading forces pinning on regardless of this flag. v1 pins to whichever sender sends the enrollment''s first email; a named-mailbox selection can layer on later.';


--
-- Name: COLUMN sequences.thread_subject_mode; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequences.thread_subject_mode IS 'keep = reply uses the root subject verbatim; re = root subject prefixed with "Re: " (only if not already present). Applies to steps 2+ in threaded mode.';


--
-- Name: COLUMN sequences.thread_failover_mode; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequences.thread_failover_mode IS 'defer = on pinned-sender failure, pause the enrollment + notify + daily digest until resolved. break = fail over to another sender and let the server-side thread reset. Only consulted when thread_replies (or pin_sender) is true.';


--
-- Name: COLUMN sequences.body_format; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.sequences.body_format IS 'Wire format for this sequence''s outbound email: html (default) or plain. plain sends text/plain, which disables open and click tracking because the pixel and rewritten hrefs cannot survive it. Cannot be changed while the sequence has active enrollments — see PUT /api/sequences/:id. As of 2026_76.';


--
-- Name: sequences_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.sequences_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sequences_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.sequences_id_seq OWNED BY public.sequences.id;


--
-- Name: sf_activity_log; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sf_activity_log (
    id integer NOT NULL,
    org_id integer NOT NULL,
    sf_object_id character varying(18) NOT NULL,
    sf_object_type character varying(50) NOT NULL,
    direction character varying(20) DEFAULT 'inbound'::character varying NOT NULL,
    processed_at timestamp with time zone DEFAULT now() NOT NULL,
    gw_action_id integer,
    gw_entity_type character varying(50),
    gw_entity_id integer
);


--
-- Name: sf_activity_log_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.sf_activity_log_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sf_activity_log_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.sf_activity_log_id_seq OWNED BY public.sf_activity_log.id;


--
-- Name: signal_defs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.signal_defs (
    id integer NOT NULL,
    org_id integer NOT NULL,
    key character varying(100) NOT NULL,
    label character varying(255) NOT NULL,
    description text,
    capability character varying(20) DEFAULT 'prioritize'::character varying NOT NULL,
    scope character varying(20) DEFAULT 'company'::character varying NOT NULL,
    function_tags jsonb DEFAULT '[]'::jsonb NOT NULL,
    predicate_type character varying(20) DEFAULT 'boolean'::character varying NOT NULL,
    reliability character varying(10) DEFAULT 'low'::character varying NOT NULL,
    source_kind character varying(20) DEFAULT 'rep_validate'::character varying NOT NULL,
    ttl_days integer,
    default_hook text,
    created_by integer,
    active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT signal_defs_capability_check CHECK (((capability)::text = ANY ((ARRAY['filter'::character varying, 'prioritize'::character varying, 'both'::character varying])::text[]))),
    CONSTRAINT signal_defs_predicate_type_check CHECK (((predicate_type)::text = ANY ((ARRAY['set'::character varying, 'number'::character varying, 'recency'::character varying, 'geo'::character varying, 'boolean'::character varying])::text[]))),
    CONSTRAINT signal_defs_reliability_check CHECK (((reliability)::text = ANY ((ARRAY['high'::character varying, 'medium'::character varying, 'low'::character varying])::text[]))),
    CONSTRAINT signal_defs_scope_check CHECK (((scope)::text = ANY ((ARRAY['company'::character varying, 'target_role'::character varying])::text[]))),
    CONSTRAINT signal_defs_source_kind_check CHECK (((source_kind)::text = ANY ((ARRAY['list'::character varying, 'enrich'::character varying, 'harvest'::character varying, 'dataset'::character varying, 'rep_validate'::character varying])::text[]))),
    CONSTRAINT signal_defs_ttl_days_check CHECK (((ttl_days IS NULL) OR (ttl_days > 0)))
);


--
-- Name: signal_defs_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.signal_defs_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: signal_defs_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.signal_defs_id_seq OWNED BY public.signal_defs.id;


--
-- Name: skill_bundles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.skill_bundles (
    id integer NOT NULL,
    scope character varying(20) NOT NULL,
    owner_org_id integer,
    name character varying(100) NOT NULL,
    version character varying(20) NOT NULL,
    manifest jsonb DEFAULT '{}'::jsonb NOT NULL,
    files jsonb NOT NULL,
    checksum character varying(64) NOT NULL,
    status character varying(20) DEFAULT 'published'::character varying NOT NULL,
    published_by integer,
    published_at timestamp with time zone DEFAULT now() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT skill_bundles_name_check CHECK (((name)::text ~ '^[a-z0-9][a-z0-9-]{1,80}$'::text)),
    CONSTRAINT skill_bundles_owner_check CHECK (((((scope)::text = 'platform'::text) AND (owner_org_id IS NULL)) OR (((scope)::text = 'org'::text) AND (owner_org_id IS NOT NULL)))),
    CONSTRAINT skill_bundles_scope_check CHECK (((scope)::text = ANY ((ARRAY['platform'::character varying, 'org'::character varying])::text[]))),
    CONSTRAINT skill_bundles_status_check CHECK (((status)::text = ANY ((ARRAY['published'::character varying, 'archived'::character varying])::text[]))),
    CONSTRAINT skill_bundles_version_check CHECK (((version)::text ~ '^[0-9]+\.[0-9]+\.[0-9]+$'::text))
);


--
-- Name: TABLE skill_bundles; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.skill_bundles IS 'Versioned skill content units (Phase 2). Published bundles are treated as immutable by the service layer (new version = new row; archive, never edit). Resolution: org pin -> newest platform bundle -> disk. Introduced 2026_63.';


--
-- Name: skill_bundles_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.skill_bundles_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: skill_bundles_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.skill_bundles_id_seq OWNED BY public.skill_bundles.id;


--
-- Name: skill_prompt_versions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.skill_prompt_versions (
    hash text NOT NULL,
    skill_name text NOT NULL,
    prompt_text text NOT NULL,
    first_seen timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: skill_runs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.skill_runs (
    id bigint NOT NULL,
    org_id integer NOT NULL,
    user_id integer,
    skill_name text NOT NULL,
    prospect_id integer,
    deal_id integer,
    input_payload jsonb NOT NULL,
    prompt_hash text,
    methodology text,
    output jsonb,
    raw_output text,
    hook_category text,
    hook_signal_id text,
    model text NOT NULL,
    input_tokens integer DEFAULT 0 NOT NULL,
    output_tokens integer DEFAULT 0 NOT NULL,
    cost_usd numeric(10,6) DEFAULT 0 NOT NULL,
    latency_ms integer,
    status text NOT NULL,
    error_detail text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    cache_read_tokens integer DEFAULT 0 NOT NULL,
    cache_creation_tokens integer DEFAULT 0 NOT NULL,
    bundle_id integer,
    bundle_version character varying(20),
    bundle_source character varying(20),
    CONSTRAINT skill_runs_status_check CHECK ((status = ANY (ARRAY['ok'::text, 'parse_failed'::text, 'execution_failed'::text, 'skipped'::text])))
);


--
-- Name: skill_runs_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.skill_runs_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: skill_runs_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.skill_runs_id_seq OWNED BY public.skill_runs.id;


--
-- Name: sla_tiers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sla_tiers (
    id integer NOT NULL,
    org_id integer NOT NULL,
    name character varying(100) NOT NULL,
    description text,
    response_target_hours numeric(6,2) DEFAULT 4 NOT NULL,
    resolution_target_hours numeric(6,2) DEFAULT 24 NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    sort_order integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: sla_tiers_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.sla_tiers_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sla_tiers_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.sla_tiers_id_seq OWNED BY public.sla_tiers.id;


--
-- Name: storage_files; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.storage_files (
    id integer NOT NULL,
    user_id integer NOT NULL,
    imported_at timestamp with time zone DEFAULT now() NOT NULL,
    deal_id integer,
    contact_id integer,
    provider character varying(50) NOT NULL,
    provider_file_id text NOT NULL,
    web_url text,
    file_name text NOT NULL,
    file_size bigint,
    mime_type character varying(255),
    category character varying(50),
    last_modified_at timestamp with time zone,
    processing_status character varying(50) DEFAULT 'pending'::character varying NOT NULL,
    processed_at timestamp with time zone,
    pipelines_run text[],
    processing_error text,
    ai_summary text,
    ai_action_items jsonb,
    ai_sentiment character varying(50),
    ai_analysis_type character varying(100),
    deal_health_signals jsonb,
    competitors_found jsonb,
    health_score_after integer,
    health_status_after character varying(20),
    actions_generated integer DEFAULT 0,
    source_label text,
    org_id integer NOT NULL,
    folder_id text,
    folder_path text[],
    handover_id integer,
    tag_source text,
    tagged_by integer,
    tagged_at timestamp with time zone,
    hidden_at timestamp with time zone,
    hidden_by integer,
    CONSTRAINT storage_files_hidden_shape_chk CHECK ((((hidden_at IS NULL) AND (hidden_by IS NULL)) OR ((hidden_at IS NOT NULL) AND (hidden_by IS NOT NULL)))),
    CONSTRAINT storage_files_tag_source_chk CHECK (((tag_source IS NULL) OR (tag_source = ANY (ARRAY['manual'::text, 'folder'::text]))))
);


--
-- Name: TABLE storage_files; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.storage_files IS 'References to files imported from cloud storage (OneDrive, Google Drive). Files are not duplicated here — web_url opens them directly in the provider. Only extracted insights and short evidence snippets are stored.';


--
-- Name: COLUMN storage_files.provider_file_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.storage_files.provider_file_id IS 'Opaque provider-specific file ID (e.g. OneDrive item ID or Google Drive file ID). Used internally for API calls — never shown to users. See source_label instead.';


--
-- Name: COLUMN storage_files.source_label; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.storage_files.source_label IS 'Human-readable identifier shown in the actions table. Format: "<Provider>: <FileName>". E.g. "OneDrive: Q3 Proposal Final.docx"';


--
-- Name: COLUMN storage_files.folder_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.storage_files.folder_id IS 'Provider id of the immediate parent folder. Populated at import from metadata the providers already fetch (Drive "parents", Graph "parentReference"). Backfilled by POST /storage/imported/:recordId/folder-url for pre-existing rows.';


--
-- Name: COLUMN storage_files.folder_path; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.storage_files.folder_path IS 'Ancestor folder ids, nearest parent first. Lets a folder mapping cover subfolders without a provider call at read time, and resolves for files added before the mapping existed.';


--
-- Name: COLUMN storage_files.handover_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.storage_files.handover_id IS 'The one project this file belongs to. Effective value, whether it was tagged directly or inherited from a mapped folder — see tag_source.';


--
-- Name: COLUMN storage_files.tag_source; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.storage_files.tag_source IS 'manual = someone tagged this file to this project and it outranks any folder mapping. folder = inherited from project_folders and may be re-resolved.';


--
-- Name: COLUMN storage_files.hidden_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.storage_files.hidden_at IS 'Suppressed from the project team view. Distinct from untagging: the link and its provenance are kept, so hiding is reversible and auditable.';


--
-- Name: storage_files_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.storage_files_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: storage_files_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.storage_files_id_seq OWNED BY public.storage_files.id;


--
-- Name: strap_actions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.strap_actions (
    id integer NOT NULL,
    strap_id integer NOT NULL,
    action_table character varying(30) DEFAULT 'actions'::character varying NOT NULL,
    action_id integer NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT strap_actions_action_table_check CHECK (((action_table)::text = ANY ((ARRAY['actions'::character varying, 'prospecting_actions'::character varying])::text[])))
);


--
-- Name: strap_actions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.strap_actions_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: strap_actions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.strap_actions_id_seq OWNED BY public.strap_actions.id;


--
-- Name: straps; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.straps (
    id integer NOT NULL,
    org_id integer NOT NULL,
    entity_type character varying(20) NOT NULL,
    entity_id integer NOT NULL,
    hurdle_type character varying(60) NOT NULL,
    hurdle_title character varying(255) NOT NULL,
    situation text,
    target text,
    response text,
    action_plan text,
    priority character varying(10) DEFAULT 'medium'::character varying NOT NULL,
    source character varying(10) DEFAULT 'auto'::character varying NOT NULL,
    auto_hurdle_type character varying(60),
    auto_hurdle_title character varying(255),
    override_by integer,
    override_reason text,
    override_at timestamp with time zone,
    status character varying(20) DEFAULT 'active'::character varying NOT NULL,
    resolved_by integer,
    resolved_at timestamp with time zone,
    resolution_type character varying(20),
    resolution_note text,
    ai_model character varying(50),
    ai_tokens_used integer,
    created_by integer NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT straps_entity_type_check CHECK (((entity_type)::text = ANY ((ARRAY['deal'::character varying, 'account'::character varying, 'prospect'::character varying, 'implementation'::character varying])::text[]))),
    CONSTRAINT straps_priority_check CHECK (((priority)::text = ANY ((ARRAY['critical'::character varying, 'high'::character varying, 'medium'::character varying, 'low'::character varying])::text[]))),
    CONSTRAINT straps_resolution_type_check CHECK (((resolution_type)::text = ANY ((ARRAY['manual'::character varying, 'auto_detected'::character varying, 'superseded'::character varying])::text[]))),
    CONSTRAINT straps_source_check CHECK (((source)::text = ANY ((ARRAY['auto'::character varying, 'manual'::character varying])::text[]))),
    CONSTRAINT straps_status_check CHECK (((status)::text = ANY ((ARRAY['active'::character varying, 'resolved'::character varying, 'superseded'::character varying])::text[])))
);


--
-- Name: straps_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.straps_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: straps_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.straps_id_seq OWNED BY public.straps.id;


--
-- Name: super_admin_audit_log; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.super_admin_audit_log (
    id integer NOT NULL,
    super_admin_id integer,
    action character varying(100) NOT NULL,
    target_type character varying(50),
    target_id integer,
    payload jsonb,
    ip_address inet,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: COLUMN super_admin_audit_log.super_admin_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.super_admin_audit_log.super_admin_id IS 'The super admin who performed the action. NULL once that user has been deleted (2026_123): the audit entry is platform history and outlives the account it names — what was done and when survives, only the attribution is lost. Readers must treat NULL as "deleted user", not as "no actor".';


--
-- Name: super_admin_audit_log_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.super_admin_audit_log_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: super_admin_audit_log_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.super_admin_audit_log_id_seq OWNED BY public.super_admin_audit_log.id;


--
-- Name: super_admins; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.super_admins (
    id integer NOT NULL,
    user_id integer NOT NULL,
    granted_by integer,
    granted_at timestamp with time zone DEFAULT now() NOT NULL,
    revoked_at timestamp with time zone,
    notes text
);


--
-- Name: super_admins_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.super_admins_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: super_admins_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.super_admins_id_seq OWNED BY public.super_admins.id;


--
-- Name: target_profiles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.target_profiles (
    id integer NOT NULL,
    org_id integer NOT NULL,
    name character varying(255) NOT NULL,
    description text,
    function_tags jsonb DEFAULT '[]'::jsonb NOT NULL,
    criteria jsonb DEFAULT '{"filters": [], "prioritizers": []}'::jsonb NOT NULL,
    created_by integer,
    active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE target_profiles; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.target_profiles IS 'Reusable, function-tagged Target Criteria sets (D3/D4). A campaign starts from one: criteria are COPIED into the campaign targeting override at creation (template, not live link). Org-shared (D10); created_by ⇒ rep-added.';


--
-- Name: target_profiles_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.target_profiles_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: target_profiles_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.target_profiles_id_seq OWNED BY public.target_profiles.id;


--
-- Name: team_dimensions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.team_dimensions (
    id integer NOT NULL,
    org_id integer NOT NULL,
    key character varying(50) NOT NULL,
    name character varying(100) NOT NULL,
    applies_to character varying(20) DEFAULT 'both'::character varying NOT NULL,
    is_system boolean DEFAULT false NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    sort_order integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT team_dimensions_applies_to_check CHECK (((applies_to)::text = ANY ((ARRAY['internal'::character varying, 'customer'::character varying, 'both'::character varying])::text[])))
);


--
-- Name: TABLE team_dimensions; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.team_dimensions IS 'Org-configurable vocabulary for team groupings. System dimensions are seeded on org creation and cannot be deleted. applies_to controls which dimension picker surfaces this entry: internal teams, customer account teams, or both.';


--
-- Name: COLUMN team_dimensions.key; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.team_dimensions.key IS 'Stable machine key — used in code, never changes after creation.';


--
-- Name: COLUMN team_dimensions.applies_to; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.team_dimensions.applies_to IS 'internal = only shown in Teams config; customer = only shown in Account Teams panel; both = shown everywhere.';


--
-- Name: team_dimensions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.team_dimensions_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: team_dimensions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.team_dimensions_id_seq OWNED BY public.team_dimensions.id;


--
-- Name: team_memberships; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.team_memberships (
    id integer NOT NULL,
    org_id integer NOT NULL,
    user_id integer NOT NULL,
    team_id integer NOT NULL,
    role character varying(30) DEFAULT 'member'::character varying,
    is_primary boolean DEFAULT true,
    created_at timestamp with time zone DEFAULT now()
);


--
-- Name: team_memberships_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.team_memberships_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: team_memberships_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.team_memberships_id_seq OWNED BY public.team_memberships.id;


--
-- Name: teams; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.teams (
    id integer NOT NULL,
    org_id integer NOT NULL,
    name character varying(150) NOT NULL,
    dimension character varying(50) NOT NULL,
    parent_team_id integer,
    description text,
    settings jsonb DEFAULT '{}'::jsonb,
    is_active boolean DEFAULT true,
    created_by integer,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now(),
    org_role_key character varying(100)
);


--
-- Name: teams_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.teams_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: teams_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.teams_id_seq OWNED BY public.teams.id;


--
-- Name: tracking_domains; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.tracking_domains (
    id integer NOT NULL,
    org_id integer NOT NULL,
    hostname character varying(255) NOT NULL,
    status character varying(20) DEFAULT 'pending'::character varying NOT NULL,
    cf_hostname_id character varying(64),
    last_checked_at timestamp with time zone,
    error_message text,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_td_status CHECK (((status)::text = ANY ((ARRAY['pending'::character varying, 'verifying'::character varying, 'active'::character varying, 'failed'::character varying, 'disabled'::character varying])::text[])))
);


--
-- Name: TABLE tracking_domains; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.tracking_domains IS 'Per-customer CNAME tracking domains (Phase 7). status=active means DNS verified AND TLS cert issued — only then does send-time decoration run. The CNAME target (track.gowarmcrm.com) is the stable customer contract; TLS provider is swappable (D38).';


--
-- Name: tracking_domains_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.tracking_domains_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: tracking_domains_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.tracking_domains_id_seq OWNED BY public.tracking_domains.id;


--
-- Name: user_linkedin_seats; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_linkedin_seats (
    id bigint NOT NULL,
    org_id integer NOT NULL,
    user_id integer NOT NULL,
    public_identifier text NOT NULL,
    display_name text,
    member_urn text,
    first_seen_at timestamp with time zone DEFAULT now() NOT NULL,
    last_seen_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE user_linkedin_seats; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.user_linkedin_seats IS 'Binds a LinkedIn member (publicIdentifier) to a GoWarm user. Created lazily on first extension connection-sync. One seat per org may bind to only one user.';


--
-- Name: COLUMN user_linkedin_seats.public_identifier; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.user_linkedin_seats.public_identifier IS 'LinkedIn /in/<slug>. Uniqueness and matching are on lower(public_identifier) per org.';


--
-- Name: user_linkedin_seats_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.user_linkedin_seats_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: user_linkedin_seats_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.user_linkedin_seats_id_seq OWNED BY public.user_linkedin_seats.id;


--
-- Name: user_module_access; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_module_access (
    id integer NOT NULL,
    org_id integer NOT NULL,
    user_id integer NOT NULL,
    module_key text NOT NULL,
    granted_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    source text,
    source_move_request_id integer,
    CONSTRAINT chk_uma_source CHECK (((source IS NULL) OR (source = 'move_request_approver'::text)))
);


--
-- Name: user_module_access_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.user_module_access_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: user_module_access_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.user_module_access_id_seq OWNED BY public.user_module_access.id;


--
-- Name: user_preferences; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_preferences (
    user_id integer NOT NULL,
    org_id integer NOT NULL,
    preferences jsonb DEFAULT '{}'::jsonb NOT NULL,
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL
);


--
-- Name: TABLE user_preferences; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.user_preferences IS 'User-level config overrides. Merged on top of org settings at runtime.';


--
-- Name: user_prompts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_prompts (
    id integer NOT NULL,
    user_id integer NOT NULL,
    template_type character varying(50) NOT NULL,
    template_data text NOT NULL,
    created_at timestamp without time zone DEFAULT now(),
    updated_at timestamp without time zone DEFAULT now(),
    org_id integer NOT NULL
);


--
-- Name: user_prompts_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.user_prompts_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: user_prompts_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.user_prompts_id_seq OWNED BY public.user_prompts.id;


--
-- Name: users; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.users (
    id integer NOT NULL,
    email character varying(255) NOT NULL,
    password_hash character varying(255) NOT NULL,
    first_name character varying(100) NOT NULL,
    last_name character varying(100) NOT NULL,
    role character varying(50) DEFAULT 'user'::character varying,
    avatar_url character varying(500),
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    outlook_connected boolean DEFAULT false,
    outlook_email character varying(255),
    org_id integer NOT NULL,
    gmail_connected boolean DEFAULT false,
    gmail_email character varying(255),
    department text,
    phone character varying(32),
    twilio_did character varying(32),
    twilio_did_sid character varying(64),
    twilio_did_provisioned_at timestamp with time zone,
    timezone text,
    calling_enabled boolean DEFAULT true NOT NULL,
    slack_user_id text,
    slack_lookup_at timestamp with time zone,
    slack_email text,
    whatsapp_phone text,
    whatsapp_opt_in_at timestamp with time zone,
    whatsapp_phone_verified_at timestamp with time zone,
    whatsapp_phone_set_by integer,
    whatsapp_phone_source text,
    CONSTRAINT users_whatsapp_phone_source_chk CHECK (((whatsapp_phone_source IS NULL) OR (whatsapp_phone_source = ANY (ARRAY['admin'::text, 'otp'::text, 'self_claimed'::text]))))
);


--
-- Name: COLUMN users.outlook_connected; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.users.outlook_connected IS 'Whether user has connected their Outlook account';


--
-- Name: COLUMN users.outlook_email; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.users.outlook_email IS 'Users Outlook email address';


--
-- Name: COLUMN users.department; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.users.department IS 'Functional department: sales | legal | implementation | customer_support | finance | executive | other';


--
-- Name: COLUMN users.whatsapp_phone; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.users.whatsapp_phone IS 'E.164 digits, no +. SECURITY BOUNDARY: this is what links a user to whatsapp_thread_participants rows and therefore decides which captured groups they may search. Must never be self-editable without verification — see whatsapp_phone_source.';


--
-- Name: COLUMN users.whatsapp_opt_in_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.users.whatsapp_opt_in_at IS 'Explicit consent timestamp. Meta requires demonstrable opt-in before business-initiated messaging; NULL means we must not template-message this user.';


--
-- Name: COLUMN users.whatsapp_phone_source; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.users.whatsapp_phone_source IS 'admin = assigned by an org admin who knows the person. otp = proven by a code sent to the number. self_claimed = entered by the user and NOT yet verified; must not grant search access.';


--
-- Name: users_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.users_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: users_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.users_id_seq OWNED BY public.users.id;


--
-- Name: whatsapp_billing_config; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.whatsapp_billing_config (
    org_id integer NOT NULL,
    billing_mode text DEFAULT 'customer_direct'::text NOT NULL,
    markup_pct numeric(6,3) DEFAULT 0 NOT NULL,
    currency text DEFAULT 'INR'::text NOT NULL,
    platform_fee numeric(12,2) DEFAULT 0 NOT NULL,
    updated_by integer,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT whatsapp_billing_mode_chk CHECK ((billing_mode = ANY (ARRAY['customer_direct'::text, 'provider_rebill'::text])))
);


--
-- Name: whatsapp_capture_requests; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.whatsapp_capture_requests (
    id integer NOT NULL,
    org_id integer NOT NULL,
    session_group_id integer NOT NULL,
    requested_by integer NOT NULL,
    reason text,
    suggested_handover_id integer,
    status text DEFAULT 'pending'::text NOT NULL,
    decided_by integer,
    decided_at timestamp with time zone,
    decision_note text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT wa_capture_requests_status_chk CHECK ((status = ANY (ARRAY['pending'::text, 'approved'::text, 'declined'::text])))
);


--
-- Name: TABLE whatsapp_capture_requests; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.whatsapp_capture_requests IS 'A user asking for a group they are in to start being captured. Approval stays with an admin because switching capture on is a data-retention decision, not a convenience one.';


--
-- Name: whatsapp_capture_requests_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.whatsapp_capture_requests_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: whatsapp_capture_requests_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.whatsapp_capture_requests_id_seq OWNED BY public.whatsapp_capture_requests.id;


--
-- Name: whatsapp_message_costs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.whatsapp_message_costs (
    id integer NOT NULL,
    org_id integer NOT NULL,
    message_id integer,
    wa_message_id text,
    thread_id integer,
    group_thread_id integer,
    category text,
    audience text DEFAULT 'any'::text NOT NULL,
    pricing_model text,
    billable boolean,
    recipient_country text,
    meta_cost_amount numeric(12,5),
    meta_cost_currency text,
    billed_amount numeric(12,5) DEFAULT 0 NOT NULL,
    billed_currency text,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: whatsapp_message_costs_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.whatsapp_message_costs_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: whatsapp_message_costs_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.whatsapp_message_costs_id_seq OWNED BY public.whatsapp_message_costs.id;


--
-- Name: whatsapp_messages; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.whatsapp_messages (
    id integer NOT NULL,
    org_id integer NOT NULL,
    thread_id integer NOT NULL,
    wa_message_id text,
    direction text NOT NULL,
    message_type text DEFAULT 'text'::text NOT NULL,
    body text,
    media_url text,
    media_mime_type text,
    media_sha256 text,
    template_id integer,
    sent_by_user_id integer,
    is_automated boolean DEFAULT false NOT NULL,
    from_phone text,
    from_name text,
    status text DEFAULT 'queued'::text NOT NULL,
    error_code text,
    error_message text,
    billable boolean,
    pricing_category text,
    sent_at timestamp with time zone,
    delivered_at timestamp with time zone,
    read_at timestamp with time zone,
    failed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    storage_file_id integer,
    media_status text,
    media_error text,
    media_reviewed_by integer,
    media_reviewed_at timestamp with time zone,
    wa_media_id text,
    media_filename text,
    media_caption text,
    media_expires_at timestamp with time zone,
    handover_id integer,
    handover_source text,
    reply_to_wa_message_id text,
    handover_tagged_by integer,
    handover_tagged_at timestamp with time zone,
    capture_source text DEFAULT 'cloud_api'::text NOT NULL,
    capture_meta jsonb,
    excluded_at timestamp with time zone,
    excluded_by integer,
    exclude_reason text,
    media_source text,
    session_media_ref jsonb,
    media_file_size bigint,
    media_removed_by integer,
    media_removed_at timestamp with time zone,
    media_removed_reason text,
    media_removed_file_name text,
    media_removed_provider text,
    media_removed_file_ref text,
    media_removed_from_provider boolean,
    CONSTRAINT wa_messages_direction_chk CHECK ((direction = ANY (ARRAY['inbound'::text, 'outbound'::text]))),
    CONSTRAINT wa_messages_handover_source_chk CHECK (((handover_source IS NULL) OR (handover_source = ANY (ARRAY['send'::text, 'reply_context'::text, 'recent_outbound'::text, 'manual_recent'::text, 'thread'::text, 'manual'::text])))),
    CONSTRAINT wa_messages_status_chk CHECK ((status = ANY (ARRAY['queued'::text, 'sent'::text, 'delivered'::text, 'read'::text, 'failed'::text, 'received'::text]))),
    CONSTRAINT whatsapp_messages_capture_source_chk CHECK ((capture_source = ANY (ARRAY['cloud_api'::text, 'session'::text]))),
    CONSTRAINT whatsapp_messages_media_source_chk CHECK (((media_source IS NULL) OR (media_source = ANY (ARRAY['cloud_api'::text, 'session'::text])))),
    CONSTRAINT whatsapp_messages_media_status_chk CHECK (((media_status IS NULL) OR (media_status = ANY (ARRAY['pending'::text, 'stored'::text, 'failed'::text, 'expired'::text, 'skipped'::text, 'removed'::text]))))
);


--
-- Name: COLUMN whatsapp_messages.media_status; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_messages.media_status IS 'pending = accepted, not yet fetched. stored = in the customer''s storage, see storage_file_id. failed = retryable. expired = Meta no longer has it, permanent loss. skipped = no storage configured, or capture is off. removed = stored, then deliberately deleted from the customer''s storage by a project member.';


--
-- Name: COLUMN whatsapp_messages.media_reviewed_by; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_messages.media_reviewed_by IS 'Who answered the Keep/Remove prompt. Absent while the answer is still outstanding, which is how the UI knows to keep asking.';


--
-- Name: COLUMN whatsapp_messages.wa_media_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_messages.wa_media_id IS 'Meta media id from the inbound webhook. Exchange for a short-lived download URL. Valid for roughly 30 days, which is the whole retry window — after that the file is gone from Meta and cannot be recovered.';


--
-- Name: COLUMN whatsapp_messages.media_expires_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_messages.media_expires_at IS 'Best-effort estimate of when Meta will drop the media, set at ingest. Drives the "expiring soon, still not stored" sweep so a stuck upload surfaces before the file is unrecoverable rather than after.';


--
-- Name: COLUMN whatsapp_messages.handover_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_messages.handover_id IS 'The project THIS message belongs to. Set from the project it was sent from (outbound) or inherited from the thread (inbound). Distinct from whatsapp_threads.handover_id, which is the project that owns the conversation as a whole — one person has exactly one direct thread, but can be on several projects.';


--
-- Name: COLUMN whatsapp_messages.handover_source; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_messages.handover_source IS 'How this message got its handover_id. send = stamped by the project it was sent from; reply_context = the customer replied to a specific message (Meta context.id); recent_outbound = inferred from the last outbound on this thread within 24h; thread = inherited from the conversation owner; manual = moved by a person.';


--
-- Name: COLUMN whatsapp_messages.reply_to_wa_message_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_messages.reply_to_wa_message_id IS 'wamid of the message this one replies to, from the webhook context object. Present only when the customer used Reply.';


--
-- Name: COLUMN whatsapp_messages.handover_tagged_by; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_messages.handover_tagged_by IS 'Who moved this message. NULL for every message whose project was inferred rather than chosen.';


--
-- Name: COLUMN whatsapp_messages.handover_tagged_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_messages.handover_tagged_at IS 'When a person last moved this message to a different project. Distinct from sent_at: moving yesterday''s reply is an action taken today, and inbound attribution compares this against the last outbound to decide which signal is fresher.';


--
-- Name: COLUMN whatsapp_messages.capture_meta; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_messages.capture_meta IS 'Session-capture provenance, mirroring the LinkedIn extension''s capture_meta discipline: { sessionId, workerVersion, baileysVersion, jid, participantJid, receivedAt, msgType }. Lets us tell later which worker build produced a row when a normaliser bug is found.';


--
-- Name: COLUMN whatsapp_messages.excluded_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_messages.excluded_at IS 'Marked as not CRM material. Hidden from project views and from search, retained for audit. Distinct from deletion: a mis-filed message was still SEEN by whoever had access, and erasing the row would erase the evidence of that.';


--
-- Name: COLUMN whatsapp_messages.media_source; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_messages.media_source IS 'cloud_api = fetch by wa_media_id from graph.facebook.com with the WABA token. session = fetch by mediaKey/directPath from the WhatsApp CDN, which only the Baileys worker can do. NULL = no attachment on this message.';


--
-- Name: COLUMN whatsapp_messages.session_media_ref; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_messages.session_media_ref IS 'Baileys media descriptor: mediaType, mediaKey (base64 — a DECRYPTION KEY), directPath, fileEncSha256, fileSha256. Held only until the bytes reach the customer''s storage, then cleared. Never populated for Cloud API media.';


--
-- Name: COLUMN whatsapp_messages.media_file_size; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_messages.media_file_size IS 'Declared size from the sender, before download. Lets the size gate reject an oversized attachment without spending bandwidth on it.';


--
-- Name: COLUMN whatsapp_messages.media_removed_file_ref; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_messages.media_removed_file_ref IS 'The provider file id of the deleted file. Kept so a removal can be traced into the customer''s own recycle bin, where both Drive and OneDrive hold it for around 30 days. Without it an accidental removal is unrecoverable the moment the row is nulled.';


--
-- Name: COLUMN whatsapp_messages.media_removed_from_provider; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_messages.media_removed_from_provider IS 'true = we deleted it from the customer''s storage. false = we could not (already gone, permission lost, token revoked) and only the project link was dropped, so the file may still exist in their Drive. Two very different facts to report to whoever asks later.';


--
-- Name: whatsapp_messages_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.whatsapp_messages_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: whatsapp_messages_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.whatsapp_messages_id_seq OWNED BY public.whatsapp_messages.id;


--
-- Name: whatsapp_rates; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.whatsapp_rates (
    id integer NOT NULL,
    category text NOT NULL,
    country text NOT NULL,
    amount numeric(12,5) NOT NULL,
    currency text DEFAULT 'INR'::text NOT NULL,
    effective_from date DEFAULT CURRENT_DATE NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: whatsapp_rates_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.whatsapp_rates_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: whatsapp_rates_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.whatsapp_rates_id_seq OWNED BY public.whatsapp_rates.id;


--
-- Name: whatsapp_session_auth; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.whatsapp_session_auth (
    session_id integer NOT NULL,
    key_id text NOT NULL,
    value_ciphertext bytea NOT NULL,
    value_iv bytea NOT NULL,
    value_tag bytea NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE whatsapp_session_auth; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.whatsapp_session_auth IS 'Baileys AuthenticationState persisted per session. Rows are written on nearly every message (Signal ratchet advance), so keep this table out of any broad audit trigger.';


--
-- Name: whatsapp_session_group_members; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.whatsapp_session_group_members (
    id integer NOT NULL,
    session_group_id integer NOT NULL,
    org_id integer NOT NULL,
    user_id integer NOT NULL,
    first_seen_at timestamp with time zone DEFAULT now() NOT NULL,
    last_seen_at timestamp with time zone DEFAULT now() NOT NULL,
    left_at timestamp with time zone
);


--
-- Name: TABLE whatsapp_session_group_members; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.whatsapp_session_group_members IS 'Org users known to be in a DECIDED group. Rows for undecided groups are not written — membership in someone''s family chat is not ours to record.';


--
-- Name: whatsapp_session_group_members_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.whatsapp_session_group_members_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: whatsapp_session_group_members_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.whatsapp_session_group_members_id_seq OWNED BY public.whatsapp_session_group_members.id;


--
-- Name: whatsapp_session_groups; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.whatsapp_session_groups (
    id integer NOT NULL,
    session_id integer NOT NULL,
    org_id integer NOT NULL,
    group_jid text NOT NULL,
    subject text,
    subject_owner_jid text,
    group_created_at timestamp with time zone,
    participant_count integer,
    thread_id integer,
    binding_status text DEFAULT 'unbound'::text NOT NULL,
    bound_by integer,
    bound_at timestamp with time zone,
    first_seen_at timestamp with time zone DEFAULT now() NOT NULL,
    last_message_at timestamp with time zone,
    message_count integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    is_watched boolean DEFAULT false NOT NULL,
    watched_by integer,
    watched_at timestamp with time zone,
    discovered_via text DEFAULT 'message'::text NOT NULL,
    media_policy text DEFAULT 'inherit'::text NOT NULL,
    media_policy_by integer,
    media_policy_at timestamp with time zone,
    CONSTRAINT wa_session_groups_binding_chk CHECK ((binding_status = ANY (ARRAY['unbound'::text, 'bound'::text, 'bound_account'::text, 'bound_pool'::text, 'ignored'::text]))),
    CONSTRAINT wa_session_groups_decided_chk CHECK (((is_watched = true) OR (binding_status = ANY (ARRAY['unbound'::text, 'bound'::text, 'bound_account'::text, 'bound_pool'::text, 'ignored'::text])))),
    CONSTRAINT wa_session_groups_discovered_chk CHECK ((discovered_via = ANY (ARRAY['snapshot'::text, 'message'::text, 'metadata'::text]))),
    CONSTRAINT whatsapp_session_groups_media_policy_chk CHECK ((media_policy = ANY (ARRAY['inherit'::text, 'all'::text, 'documents'::text, 'none'::text])))
);


--
-- Name: TABLE whatsapp_session_groups; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.whatsapp_session_groups IS 'Groups a human has DECIDED about — watched, or bound to a project. NOT a catalogue of every group the number belongs to. The full list is fetched live from the worker and held in API memory with a short TTL; it is never persisted. Cataloguing everything created a 306-row table of one person''s alumni groups, residents'' associations and birthday threads, retained indefinitely, about people with no relationship to this product.';


--
-- Name: COLUMN whatsapp_session_groups.binding_status; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_session_groups.binding_status IS 'unbound = captured but nobody has said how this group is organised (shows in triage). bound = bound to ONE project; the thread carries its handover_id and messages inherit it. bound_account = organised around a vendor/partner account; thread handover_id deliberately NULL. bound_pool = an internal group covering several declared projects; likewise NULL. ignored = a human said this group is not project traffic. The three bound_* shapes are spelled out in the column rather than left to be inferred from conversation_bindings, so retagging and reporting stay a status read.';


--
-- Name: COLUMN whatsapp_session_groups.is_watched; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_session_groups.is_watched IS 'Explicit opt-in to storing message content from this group. In allowlist mode this is the ONLY thing that permits capture — binding to a project does not imply it, because someone may want to review a group before its contents are retained.';


--
-- Name: COLUMN whatsapp_session_groups.media_policy; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_session_groups.media_policy IS 'inherit (default) = follow the session switch and the project''s media_capture_mode. all = capture every attachment. documents = capture documents only; photos, video, audio and stickers are marked skipped, not lost quietly. none = capture no attachments from this group.';


--
-- Name: COLUMN whatsapp_session_groups.media_policy_by; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_session_groups.media_policy_by IS 'Who set the override. A group whose attachments are not being captured should be answerable to a person, not to a default.';


--
-- Name: whatsapp_session_groups_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.whatsapp_session_groups_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: whatsapp_session_groups_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.whatsapp_session_groups_id_seq OWNED BY public.whatsapp_session_groups.id;


--
-- Name: whatsapp_sessions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.whatsapp_sessions (
    id integer NOT NULL,
    org_id integer NOT NULL,
    label text,
    wa_phone text,
    push_name text,
    status text DEFAULT 'pending_qr'::text NOT NULL,
    status_detail text,
    connected_at timestamp with time zone,
    last_seen_at timestamp with time zone,
    last_message_at timestamp with time zone,
    phone_last_seen_at timestamp with time zone,
    capture_enabled boolean DEFAULT true NOT NULL,
    capture_media boolean DEFAULT false NOT NULL,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    heartbeat_at timestamp with time zone,
    heartbeat_seconds integer DEFAULT 60 NOT NULL,
    flush_interval_ms integer DEFAULT 2000 NOT NULL,
    batch_max integer DEFAULT 50 NOT NULL,
    stale_socket_minutes integer DEFAULT 20 NOT NULL,
    reconnect_max_seconds integer DEFAULT 300 NOT NULL,
    reconnect_count integer DEFAULT 0 NOT NULL,
    last_reconnect_at timestamp with time zone,
    phone_confirmed_by integer,
    capture_mode text DEFAULT 'allowlist'::text NOT NULL,
    media_max_bytes bigint DEFAULT 26214400 NOT NULL,
    media_retention_days integer DEFAULT 14 NOT NULL,
    late_joiner_history text DEFAULT 'from_join'::text NOT NULL,
    CONSTRAINT wa_sessions_late_joiner_history_chk CHECK ((late_joiner_history = ANY (ARRAY['from_join'::text, 'all'::text]))),
    CONSTRAINT whatsapp_sessions_capture_mode_chk CHECK ((capture_mode = ANY (ARRAY['allowlist'::text, 'all'::text]))),
    CONSTRAINT whatsapp_sessions_config_chk CHECK ((((heartbeat_seconds >= 15) AND (heartbeat_seconds <= 3600)) AND ((flush_interval_ms >= 250) AND (flush_interval_ms <= 60000)) AND ((batch_max >= 1) AND (batch_max <= 500)) AND ((stale_socket_minutes >= 5) AND (stale_socket_minutes <= 1440)) AND ((reconnect_max_seconds >= 10) AND (reconnect_max_seconds <= 3600)))),
    CONSTRAINT whatsapp_sessions_media_chk CHECK ((((media_max_bytes >= 1048576) AND (media_max_bytes <= 104857600)) AND ((media_retention_days >= 1) AND (media_retention_days <= 30)))),
    CONSTRAINT whatsapp_sessions_status_chk CHECK ((status = ANY (ARRAY['pending_qr'::text, 'connecting'::text, 'connected'::text, 'disconnected'::text, 'logged_out'::text, 'disabled'::text])))
);


--
-- Name: TABLE whatsapp_sessions; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.whatsapp_sessions IS 'A WhatsApp number observed via a companion-device client. Read-only by design: this table has no send-side columns and the worker never calls sendMessage or readMessages.';


--
-- Name: COLUMN whatsapp_sessions.phone_last_seen_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_sessions.phone_last_seen_at IS 'When the PRIMARY handset was last confirmed opened. Not detectable from the protocol — set by a human via the admin UI. WhatsApp unlinks all companion devices at 14 days.';


--
-- Name: COLUMN whatsapp_sessions.heartbeat_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_sessions.heartbeat_at IS 'Written on a timer whether or not messages arrive. Staleness here means the worker is not running; staleness in last_seen_at only means nobody messaged.';


--
-- Name: COLUMN whatsapp_sessions.stale_socket_minutes; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_sessions.stale_socket_minutes IS 'Watchdog threshold. Baileys can hold a socket WhatsApp has abandoned — connection.update never fires, messages never arrive, and status stays "connected". This is what catches that.';


--
-- Name: COLUMN whatsapp_sessions.capture_mode; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_sessions.capture_mode IS 'allowlist = store messages only from is_watched groups (default; safe on a number with unrelated groups). all = store everything except binding_status=''ignored'' (only sane on a dedicated SIM).';


--
-- Name: COLUMN whatsapp_sessions.media_max_bytes; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_sessions.media_max_bytes IS 'Largest session attachment the worker will download. Default 25 MB. Above it the message is marked skipped with the size in the reason, so the loss is visible and a human can raise the cap and retry rather than wonder where the file went.';


--
-- Name: COLUMN whatsapp_sessions.media_retention_days; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_sessions.media_retention_days IS 'Assumed WhatsApp CDN retention for companion-device media, in days. Default 14. Only an estimate: WhatsApp does not document it, and updateMediaMessage — the re-upload request that would remove the guesswork — is deliberately never called, because it makes the session transmit.';


--
-- Name: COLUMN whatsapp_sessions.late_joiner_history; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_sessions.late_joiner_history IS 'What a member we watched JOIN may read. from_join = from when we first knew they were in the group (default). all = the whole captured group. No effect on members whose absence was never observed.';


--
-- Name: whatsapp_session_health; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.whatsapp_session_health AS
 SELECT id,
    org_id,
    wa_phone,
    status,
    heartbeat_at,
    (EXTRACT(epoch FROM (now() - heartbeat_at)) / (60)::numeric) AS heartbeat_stale_minutes,
    (EXTRACT(epoch FROM (now() - phone_last_seen_at)) / (86400)::numeric) AS phone_stale_days,
    reconnect_count,
    last_reconnect_at,
    ((status = 'connected'::text) AND (heartbeat_at IS NOT NULL) AND (heartbeat_at < (now() - (((heartbeat_seconds * 3) || ' seconds'::text))::interval))) AS heartbeat_stale,
    (status = 'logged_out'::text) AS needs_rescan
   FROM public.whatsapp_sessions s
  WHERE (status <> 'disabled'::text);


--
-- Name: whatsapp_sessions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.whatsapp_sessions_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: whatsapp_sessions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.whatsapp_sessions_id_seq OWNED BY public.whatsapp_sessions.id;


--
-- Name: whatsapp_template_grants; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.whatsapp_template_grants (
    id integer NOT NULL,
    org_id integer NOT NULL,
    template_id integer NOT NULL,
    user_id integer NOT NULL,
    granted_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: whatsapp_template_grants_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.whatsapp_template_grants_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: whatsapp_template_grants_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.whatsapp_template_grants_id_seq OWNED BY public.whatsapp_template_grants.id;


--
-- Name: whatsapp_templates; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.whatsapp_templates (
    id integer NOT NULL,
    org_id integer NOT NULL,
    name text NOT NULL,
    language text DEFAULT 'en'::text NOT NULL,
    category text NOT NULL,
    meta_template_id text,
    body_text text NOT NULL,
    header_text text,
    footer_text text,
    variable_map jsonb DEFAULT '[]'::jsonb NOT NULL,
    status text DEFAULT 'draft'::text NOT NULL,
    rejection_reason text,
    purpose text,
    submitted_at timestamp with time zone,
    approved_at timestamp with time zone,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    review_status text DEFAULT 'admin_approved'::text NOT NULL,
    review_reason text,
    reviewed_by integer,
    reviewed_at timestamp with time zone,
    audience text DEFAULT 'any'::text NOT NULL,
    visibility text DEFAULT 'org'::text NOT NULL,
    CONSTRAINT whatsapp_templates_audience_chk CHECK ((audience = ANY (ARRAY['internal'::text, 'customer'::text, 'any'::text]))),
    CONSTRAINT whatsapp_templates_category_chk CHECK ((category = ANY (ARRAY['UTILITY'::text, 'MARKETING'::text, 'AUTHENTICATION'::text]))),
    CONSTRAINT whatsapp_templates_review_status_chk CHECK ((review_status = ANY (ARRAY['proposed'::text, 'admin_approved'::text, 'admin_rejected'::text]))),
    CONSTRAINT whatsapp_templates_status_chk CHECK ((status = ANY (ARRAY['draft'::text, 'pending'::text, 'approved'::text, 'rejected'::text, 'paused'::text, 'disabled'::text]))),
    CONSTRAINT whatsapp_templates_visibility_chk CHECK ((visibility = ANY (ARRAY['org'::text, 'grant'::text])))
);


--
-- Name: COLUMN whatsapp_templates.category; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_templates.category IS 'Drives cost. In India (Jan 2026 rate card) UTILITY is ~Rs 0.115 per delivered message vs MARKETING at ~Rs 0.863 — roughly 7.5x. Every operational GoWarmCRM notification (milestone due, sign-off request, status change) is legitimately UTILITY. Mis-categorising these as MARKETING is the single most expensive mistake available on this channel.';


--
-- Name: COLUMN whatsapp_templates.variable_map; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_templates.variable_map IS 'Ordered array of dot-paths resolved against the send context, e.g. ["stakeholder.name","commitment.description","commitment.dueDate"] maps to {{1}},{{2}},{{3}}.';


--
-- Name: whatsapp_templates_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.whatsapp_templates_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: whatsapp_templates_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.whatsapp_templates_id_seq OWNED BY public.whatsapp_templates.id;


--
-- Name: whatsapp_thread_participants; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.whatsapp_thread_participants (
    id integer NOT NULL,
    thread_id integer NOT NULL,
    org_id integer NOT NULL,
    wa_phone text NOT NULL,
    display_name text,
    user_id integer,
    contact_id integer,
    side text DEFAULT 'customer'::text NOT NULL,
    joined_at timestamp with time zone,
    left_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    joined_source text DEFAULT 'unknown'::text NOT NULL,
    history_bounded boolean DEFAULT false NOT NULL,
    CONSTRAINT wa_participants_bounded_chk CHECK (((history_bounded = false) OR (joined_source <> 'first_roster'::text))),
    CONSTRAINT wa_participants_joined_source_chk CHECK ((joined_source = ANY (ARRAY['first_roster'::text, 'later_roster'::text, 'first_message'::text, 'unknown'::text]))),
    CONSTRAINT wa_participants_side_chk CHECK ((side = ANY (ARRAY['customer'::text, 'internal'::text])))
);


--
-- Name: COLUMN whatsapp_thread_participants.joined_source; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_thread_participants.joined_source IS 'How this membership was learned: first_roster (in the first roster synced for the thread), later_roster, first_message (seen speaking), unknown (recorded before 2026_143).';


--
-- Name: COLUMN whatsapp_thread_participants.history_bounded; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_thread_participants.history_bounded IS 'True only when we OBSERVED this person''s absence: the thread had already been rostered and they were not in it. Read by whatsappAccess.buildVisibilityClause; false means no lower bound, because a bound would be a guess.';


--
-- Name: whatsapp_thread_participants_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.whatsapp_thread_participants_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: whatsapp_thread_participants_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.whatsapp_thread_participants_id_seq OWNED BY public.whatsapp_thread_participants.id;


--
-- Name: whatsapp_threads; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.whatsapp_threads (
    id integer NOT NULL,
    org_id integer NOT NULL,
    kind text DEFAULT 'direct'::text NOT NULL,
    wa_phone text,
    wa_group_id text,
    group_subject text,
    group_invite_link text,
    handover_id integer,
    deal_id integer,
    account_id integer,
    contact_id integer,
    prospect_id integer,
    client_id integer,
    last_inbound_at timestamp with time zone,
    last_outbound_at timestamp with time zone,
    window_expires_at timestamp with time zone,
    opt_in_at timestamp with time zone,
    opt_in_source text,
    opt_out_at timestamp with time zone,
    status text DEFAULT 'active'::text NOT NULL,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    source text DEFAULT 'cloud_api'::text NOT NULL,
    roster_synced_at timestamp with time zone,
    CONSTRAINT whatsapp_threads_identity_chk CHECK ((((kind = 'direct'::text) AND (wa_phone IS NOT NULL)) OR ((kind = 'group'::text) AND (wa_group_id IS NOT NULL)))),
    CONSTRAINT whatsapp_threads_kind_chk CHECK ((kind = ANY (ARRAY['direct'::text, 'group'::text]))),
    CONSTRAINT whatsapp_threads_session_group_only_chk CHECK (((source <> 'session'::text) OR (kind = 'group'::text))),
    CONSTRAINT whatsapp_threads_source_chk CHECK ((source = ANY (ARRAY['cloud_api'::text, 'session'::text]))),
    CONSTRAINT whatsapp_threads_status_chk CHECK ((status = ANY (ARRAY['active'::text, 'archived'::text, 'blocked'::text])))
);


--
-- Name: COLUMN whatsapp_threads.wa_group_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_threads.wa_group_id IS 'Groups API group ID. Only ever set by group creation through our own API call — an existing consumer-app group cannot be adopted, and only one Cloud API business may occupy a group.';


--
-- Name: COLUMN whatsapp_threads.window_expires_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_threads.window_expires_at IS 'last_inbound_at + 24h. While in the future, free-form (non-template) sends are permitted and currently free. Note: Meta has announced service-message pricing changes effective 1 Oct 2026 — the permission stays, the "free" part does not. Do not hard-code the assumption that inside-window sends cost nothing.';


--
-- Name: COLUMN whatsapp_threads.source; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_threads.source IS 'Which transport owns this thread. cloud_api = Meta Graph, sendable. session = observed via a companion-device client, READ-ONLY — wa_group_id holds a JID, not a Meta group id, and any Graph send against it will fail. listSendTargets() must exclude source=''session''.';


--
-- Name: COLUMN whatsapp_threads.roster_synced_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.whatsapp_threads.roster_synced_at IS 'When a participant roster was last synced for this thread. NULL means we have never held a membership list for it, which is why someone seen only speaking cannot be treated as a late joiner.';


--
-- Name: whatsapp_threads_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.whatsapp_threads_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: whatsapp_threads_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.whatsapp_threads_id_seq OWNED BY public.whatsapp_threads.id;


--
-- Name: workflow_branches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.workflow_branches (
    id integer NOT NULL,
    step_id integer NOT NULL,
    condition jsonb NOT NULL,
    true_step_id integer,
    false_step_id integer,
    sort_order integer DEFAULT 0 NOT NULL
);


--
-- Name: workflow_branches_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.workflow_branches_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: workflow_branches_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.workflow_branches_id_seq OWNED BY public.workflow_branches.id;


--
-- Name: workflow_executions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.workflow_executions (
    id integer NOT NULL,
    workflow_id integer NOT NULL,
    entity_id integer NOT NULL,
    entity_type character varying(20) NOT NULL,
    status character varying(20) DEFAULT 'running'::character varying NOT NULL,
    triggered_by integer,
    trigger character varying(30) NOT NULL,
    step_results jsonb DEFAULT '{}'::jsonb NOT NULL,
    started_at timestamp with time zone DEFAULT now() NOT NULL,
    completed_at timestamp with time zone,
    metadata jsonb DEFAULT '{}'::jsonb NOT NULL
);


--
-- Name: workflow_executions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.workflow_executions_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: workflow_executions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.workflow_executions_id_seq OWNED BY public.workflow_executions.id;


--
-- Name: workflow_rules; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.workflow_rules (
    id integer NOT NULL,
    step_id integer,
    org_id integer,
    entity character varying(20) NOT NULL,
    rule_type character varying(30) NOT NULL,
    name character varying(255) NOT NULL,
    severity character varying(10) DEFAULT 'block'::character varying NOT NULL,
    trigger character varying(30) NOT NULL,
    conditions jsonb DEFAULT '{}'::jsonb NOT NULL,
    action jsonb DEFAULT '{}'::jsonb NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    is_locked boolean DEFAULT false NOT NULL,
    sort_order integer DEFAULT 0 NOT NULL,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: workflow_rules_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.workflow_rules_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: workflow_rules_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.workflow_rules_id_seq OWNED BY public.workflow_rules.id;


--
-- Name: workflow_steps; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.workflow_steps (
    id integer NOT NULL,
    workflow_id integer NOT NULL,
    step_type character varying(20) NOT NULL,
    name character varying(255) NOT NULL,
    sort_order integer DEFAULT 0 NOT NULL,
    on_pass integer,
    on_fail integer,
    exec_mode character varying(10) DEFAULT 'sync'::character varying NOT NULL,
    depends_on integer[] DEFAULT '{}'::integer[] NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: workflow_steps_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.workflow_steps_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: workflow_steps_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.workflow_steps_id_seq OWNED BY public.workflow_steps.id;


--
-- Name: workflows; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.workflows (
    id integer NOT NULL,
    org_id integer,
    scope character varying(20) DEFAULT 'org'::character varying NOT NULL,
    entity character varying(20) NOT NULL,
    trigger character varying(30) NOT NULL,
    name character varying(255) NOT NULL,
    description text,
    is_active boolean DEFAULT true NOT NULL,
    is_locked boolean DEFAULT false NOT NULL,
    created_by integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: workflows_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.workflows_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: workflows_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.workflows_id_seq OWNED BY public.workflows.id;


--
-- Name: contact_emails; Type: TABLE; Schema: stg; Owner: -
--

CREATE TABLE stg.contact_emails (
    email text,
    mongo_contact_id text
);


--
-- Name: contact_organizations; Type: TABLE; Schema: stg; Owner: -
--

CREATE TABLE stg.contact_organizations (
    doc jsonb
);


--
-- Name: emails; Type: TABLE; Schema: stg; Owner: -
--

CREATE TABLE stg.emails (
    doc jsonb
);


--
-- Name: internal_domains; Type: TABLE; Schema: stg; Owner: -
--

CREATE TABLE stg.internal_domains (
    domain text NOT NULL
);


--
-- Name: linkedin_message_history; Type: TABLE; Schema: stg; Owner: -
--

CREATE TABLE stg.linkedin_message_history (
    doc jsonb
);


--
-- Name: pavan_account_ids; Type: TABLE; Schema: stg; Owner: -
--

CREATE TABLE stg.pavan_account_ids (
    mongo_id text NOT NULL
);


--
-- Name: pavan_addr; Type: TABLE; Schema: stg; Owner: -
--

CREATE TABLE stg.pavan_addr (
    addr text
);


--
-- Name: pavan_contact_ids; Type: TABLE; Schema: stg; Owner: -
--

CREATE TABLE stg.pavan_contact_ids (
    mongo_id text NOT NULL
);


--
-- Name: target_workspace_contacts; Type: TABLE; Schema: stg; Owner: -
--

CREATE TABLE stg.target_workspace_contacts (
    contact_id text,
    workspace_name text,
    workspace_id text
);


--
-- Name: tenant_contact_records; Type: TABLE; Schema: stg; Owner: -
--

CREATE TABLE stg.tenant_contact_records (
    doc jsonb
);


--
-- Name: tenant_user_contact_lists; Type: TABLE; Schema: stg; Owner: -
--

CREATE TABLE stg.tenant_user_contact_lists (
    doc jsonb
);


--
-- Name: tenants; Type: TABLE; Schema: stg; Owner: -
--

CREATE TABLE stg.tenants (
    doc jsonb
);


--
-- Name: user_addresses; Type: TABLE; Schema: stg; Owner: -
--

CREATE TABLE stg.user_addresses (
    batch text NOT NULL,
    address text NOT NULL,
    source text NOT NULL,
    approved boolean DEFAULT true
);


--
-- Name: users; Type: TABLE; Schema: stg; Owner: -
--

CREATE TABLE stg.users (
    doc jsonb
);


--
-- Name: account_hierarchy id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_hierarchy ALTER COLUMN id SET DEFAULT nextval('public.account_hierarchy_id_seq'::regclass);


--
-- Name: account_relationships id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_relationships ALTER COLUMN id SET DEFAULT nextval('public.account_relationships_id_seq'::regclass);


--
-- Name: account_team_members id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_team_members ALTER COLUMN id SET DEFAULT nextval('public.account_team_members_id_seq'::regclass);


--
-- Name: account_teams id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_teams ALTER COLUMN id SET DEFAULT nextval('public.account_teams_id_seq'::regclass);


--
-- Name: accounts id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts ALTER COLUMN id SET DEFAULT nextval('public.accounts_id_seq'::regclass);


--
-- Name: action_config id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.action_config ALTER COLUMN id SET DEFAULT nextval('public.action_config_id_seq'::regclass);


--
-- Name: action_suggestions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.action_suggestions ALTER COLUMN id SET DEFAULT nextval('public.action_suggestions_id_seq'::regclass);


--
-- Name: actions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.actions ALTER COLUMN id SET DEFAULT nextval('public.actions_id_seq'::regclass);


--
-- Name: activity_inflow_events id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activity_inflow_events ALTER COLUMN id SET DEFAULT nextval('public.activity_inflow_events_id_seq'::regclass);


--
-- Name: agent_proposals id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.agent_proposals ALTER COLUMN id SET DEFAULT nextval('public.agent_proposals_id_seq'::regclass);


--
-- Name: ai_kill_switch_log id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_kill_switch_log ALTER COLUMN id SET DEFAULT nextval('public.ai_kill_switch_log_id_seq'::regclass);


--
-- Name: ai_processing_log id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_processing_log ALTER COLUMN id SET DEFAULT nextval('public.ai_processing_log_id_seq'::regclass);


--
-- Name: ai_token_usage id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_token_usage ALTER COLUMN id SET DEFAULT nextval('public.ai_token_usage_id_seq'::regclass);


--
-- Name: baseline_reports id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.baseline_reports ALTER COLUMN id SET DEFAULT nextval('public.baseline_reports_id_seq'::regclass);


--
-- Name: baseline_snapshots id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.baseline_snapshots ALTER COLUMN id SET DEFAULT nextval('public.baseline_snapshots_id_seq'::regclass);


--
-- Name: boq_items id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boq_items ALTER COLUMN id SET DEFAULT nextval('public.boq_items_id_seq'::regclass);


--
-- Name: boq_progress id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boq_progress ALTER COLUMN id SET DEFAULT nextval('public.boq_progress_id_seq'::regclass);


--
-- Name: boq_variations id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boq_variations ALTER COLUMN id SET DEFAULT nextval('public.boq_variations_id_seq'::regclass);


--
-- Name: boqs id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boqs ALTER COLUMN id SET DEFAULT nextval('public.boqs_id_seq'::regclass);


--
-- Name: calendar_sync_history id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.calendar_sync_history ALTER COLUMN id SET DEFAULT nextval('public.calendar_sync_history_id_seq'::regclass);


--
-- Name: calls id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.calls ALTER COLUMN id SET DEFAULT nextval('public.calls_id_seq'::regclass);


--
-- Name: case_notes id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_notes ALTER COLUMN id SET DEFAULT nextval('public.case_notes_id_seq'::regclass);


--
-- Name: case_plays id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_plays ALTER COLUMN id SET DEFAULT nextval('public.case_plays_id_seq'::regclass);


--
-- Name: case_status_history id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_status_history ALTER COLUMN id SET DEFAULT nextval('public.case_status_history_id_seq'::regclass);


--
-- Name: cases id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cases ALTER COLUMN id SET DEFAULT nextval('public.cases_id_seq'::regclass);


--
-- Name: client_activities id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_activities ALTER COLUMN id SET DEFAULT nextval('public.client_activities_id_seq'::regclass);


--
-- Name: client_portal_users id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_portal_users ALTER COLUMN id SET DEFAULT nextval('public.client_portal_users_id_seq'::regclass);


--
-- Name: client_team_members id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_team_members ALTER COLUMN id SET DEFAULT nextval('public.client_team_members_id_seq'::regclass);


--
-- Name: clients id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.clients ALTER COLUMN id SET DEFAULT nextval('public.clients_id_seq'::regclass);


--
-- Name: communication_stewards id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.communication_stewards ALTER COLUMN id SET DEFAULT nextval('public.communication_stewards_id_seq'::regclass);


--
-- Name: competitors id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.competitors ALTER COLUMN id SET DEFAULT nextval('public.competitors_id_seq'::regclass);


--
-- Name: connection_job_events id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.connection_job_events ALTER COLUMN id SET DEFAULT nextval('public.connection_job_events_id_seq'::regclass);


--
-- Name: connection_snapshot_rows id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.connection_snapshot_rows ALTER COLUMN id SET DEFAULT nextval('public.connection_snapshot_rows_id_seq'::regclass);


--
-- Name: connection_snapshots id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.connection_snapshots ALTER COLUMN id SET DEFAULT nextval('public.connection_snapshots_id_seq'::regclass);


--
-- Name: contact_activities id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contact_activities ALTER COLUMN id SET DEFAULT nextval('public.contact_activities_id_seq'::regclass);


--
-- Name: contact_dotted_lines id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contact_dotted_lines ALTER COLUMN id SET DEFAULT nextval('public.contact_dotted_lines_id_seq'::regclass);


--
-- Name: contact_identities id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contact_identities ALTER COLUMN id SET DEFAULT nextval('public.contact_identities_id_seq'::regclass);


--
-- Name: contact_roles id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contact_roles ALTER COLUMN id SET DEFAULT nextval('public.contact_roles_id_seq'::regclass);


--
-- Name: contacts id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contacts ALTER COLUMN id SET DEFAULT nextval('public.contacts_id_seq'::regclass);


--
-- Name: contract_approval_config id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_approval_config ALTER COLUMN id SET DEFAULT nextval('public.contract_approval_config_id_seq'::regclass);


--
-- Name: contract_approvals id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_approvals ALTER COLUMN id SET DEFAULT nextval('public.contract_approvals_id_seq'::regclass);


--
-- Name: contract_document_versions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_document_versions ALTER COLUMN id SET DEFAULT nextval('public.contract_document_versions_id_seq'::regclass);


--
-- Name: contract_events id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_events ALTER COLUMN id SET DEFAULT nextval('public.contract_events_id_seq'::regclass);


--
-- Name: contract_play_instances id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_play_instances ALTER COLUMN id SET DEFAULT nextval('public.contract_play_instances_id_seq'::regclass);


--
-- Name: contract_plays id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_plays ALTER COLUMN id SET DEFAULT nextval('public.contract_plays_id_seq'::regclass);


--
-- Name: contract_signatories id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_signatories ALTER COLUMN id SET DEFAULT nextval('public.contract_signatories_id_seq'::regclass);


--
-- Name: contract_templates id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_templates ALTER COLUMN id SET DEFAULT nextval('public.contract_templates_id_seq'::regclass);


--
-- Name: contract_workflow_config id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_workflow_config ALTER COLUMN id SET DEFAULT nextval('public.contract_workflow_config_id_seq'::regclass);


--
-- Name: contracts id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contracts ALTER COLUMN id SET DEFAULT nextval('public.contracts_id_seq'::regclass);


--
-- Name: conversation_bindings id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.conversation_bindings ALTER COLUMN id SET DEFAULT nextval('public.conversation_bindings_id_seq'::regclass);


--
-- Name: conversation_project_candidates id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.conversation_project_candidates ALTER COLUMN id SET DEFAULT nextval('public.conversation_project_candidates_id_seq'::regclass);


--
-- Name: conversation_starters id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.conversation_starters ALTER COLUMN id SET DEFAULT nextval('public.conversation_starters_id_seq'::regclass);


--
-- Name: crm_connections id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.crm_connections ALTER COLUMN id SET DEFAULT nextval('public.crm_connections_id_seq'::regclass);


--
-- Name: crm_schema_snapshots id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.crm_schema_snapshots ALTER COLUMN id SET DEFAULT nextval('public.crm_schema_snapshots_id_seq'::regclass);


--
-- Name: custom_field_defs id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.custom_field_defs ALTER COLUMN id SET DEFAULT nextval('public.custom_field_defs_id_seq'::regclass);


--
-- Name: daily_activity_types id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_activity_types ALTER COLUMN id SET DEFAULT nextval('public.daily_activity_types_id_seq'::regclass);


--
-- Name: daily_work_entries id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_entries ALTER COLUMN id SET DEFAULT nextval('public.daily_work_entries_id_seq'::regclass);


--
-- Name: daily_work_exceptions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_exceptions ALTER COLUMN id SET DEFAULT nextval('public.daily_work_exceptions_id_seq'::regclass);


--
-- Name: daily_work_items id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_items ALTER COLUMN id SET DEFAULT nextval('public.daily_work_items_id_seq'::regclass);


--
-- Name: daily_work_move_approvals id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_approvals ALTER COLUMN id SET DEFAULT nextval('public.daily_work_move_approvals_id_seq'::regclass);


--
-- Name: daily_work_move_batches id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_batches ALTER COLUMN id SET DEFAULT nextval('public.daily_work_move_batches_id_seq'::regclass);


--
-- Name: daily_work_move_entries id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_entries ALTER COLUMN id SET DEFAULT nextval('public.daily_work_move_entries_id_seq'::regclass);


--
-- Name: daily_work_move_requests id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_requests ALTER COLUMN id SET DEFAULT nextval('public.daily_work_move_requests_id_seq'::regclass);


--
-- Name: daily_work_schedules id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_schedules ALTER COLUMN id SET DEFAULT nextval('public.daily_work_schedules_id_seq'::regclass);


--
-- Name: deal_activities id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_activities ALTER COLUMN id SET DEFAULT nextval('public.deal_activities_id_seq'::regclass);


--
-- Name: deal_health_config id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_health_config ALTER COLUMN id SET DEFAULT nextval('public.deal_health_config_id_seq'::regclass);


--
-- Name: deal_play_assignees id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_play_assignees ALTER COLUMN id SET DEFAULT nextval('public.deal_play_assignees_id_seq'::regclass);


--
-- Name: deal_play_instances id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_play_instances ALTER COLUMN id SET DEFAULT nextval('public.deal_play_instances_id_seq'::regclass);


--
-- Name: deal_products id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_products ALTER COLUMN id SET DEFAULT nextval('public.deal_products_id_seq'::regclass);


--
-- Name: deal_stage_history id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_stage_history ALTER COLUMN id SET DEFAULT nextval('public.deal_stage_history_id_seq'::regclass);


--
-- Name: deal_team_members id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_team_members ALTER COLUMN id SET DEFAULT nextval('public.deal_team_members_id_seq'::regclass);


--
-- Name: deal_value_history id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_value_history ALTER COLUMN id SET DEFAULT nextval('public.deal_value_history_id_seq'::regclass);


--
-- Name: deals id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deals ALTER COLUMN id SET DEFAULT nextval('public.deals_id_seq'::regclass);


--
-- Name: discovered_models id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.discovered_models ALTER COLUMN id SET DEFAULT nextval('public.discovered_models_id_seq'::regclass);


--
-- Name: domain_health_daily id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.domain_health_daily ALTER COLUMN id SET DEFAULT nextval('public.domain_health_daily_id_seq'::regclass);


--
-- Name: email_delivery_events id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.email_delivery_events ALTER COLUMN id SET DEFAULT nextval('public.email_delivery_events_id_seq'::regclass);


--
-- Name: email_engagement_events id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.email_engagement_events ALTER COLUMN id SET DEFAULT nextval('public.email_engagement_events_id_seq'::regclass);


--
-- Name: email_filter_log id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.email_filter_log ALTER COLUMN id SET DEFAULT nextval('public.email_filter_log_id_seq'::regclass);


--
-- Name: email_sync_history id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.email_sync_history ALTER COLUMN id SET DEFAULT nextval('public.email_sync_history_id_seq'::regclass);


--
-- Name: email_threads id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.email_threads ALTER COLUMN id SET DEFAULT nextval('public.email_threads_id_seq'::regclass);


--
-- Name: emails id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.emails ALTER COLUMN id SET DEFAULT nextval('public.emails_id_seq'::regclass);


--
-- Name: enrichment_credit_log id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.enrichment_credit_log ALTER COLUMN id SET DEFAULT nextval('public.enrichment_credit_log_id_seq'::regclass);


--
-- Name: entity_custom_fields id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.entity_custom_fields ALTER COLUMN id SET DEFAULT nextval('public.entity_custom_fields_id_seq'::regclass);


--
-- Name: entity_signals id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.entity_signals ALTER COLUMN id SET DEFAULT nextval('public.entity_signals_id_seq'::regclass);


--
-- Name: holiday_calendar_dates id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holiday_calendar_dates ALTER COLUMN id SET DEFAULT nextval('public.holiday_calendar_dates_id_seq'::regclass);


--
-- Name: holiday_calendars id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holiday_calendars ALTER COLUMN id SET DEFAULT nextval('public.holiday_calendars_id_seq'::regclass);


--
-- Name: linkedin_connections id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.linkedin_connections ALTER COLUMN id SET DEFAULT nextval('public.linkedin_connections_id_seq'::regclass);


--
-- Name: linkedin_message_events id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.linkedin_message_events ALTER COLUMN id SET DEFAULT nextval('public.linkedin_message_events_id_seq'::regclass);


--
-- Name: linkedin_profiles id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.linkedin_profiles ALTER COLUMN id SET DEFAULT nextval('public.linkedin_profiles_id_seq'::regclass);


--
-- Name: list_signal_mappings id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.list_signal_mappings ALTER COLUMN id SET DEFAULT nextval('public.list_signal_mappings_id_seq'::regclass);


--
-- Name: meeting_transcripts id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meeting_transcripts ALTER COLUMN id SET DEFAULT nextval('public.meeting_transcripts_id_seq'::regclass);


--
-- Name: meetings id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meetings ALTER COLUMN id SET DEFAULT nextval('public.meetings_id_seq'::regclass);


--
-- Name: merged_contacts_archive id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merged_contacts_archive ALTER COLUMN id SET DEFAULT nextval('public.merged_contacts_archive_id_seq'::regclass);


--
-- Name: module_access_requests id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.module_access_requests ALTER COLUMN id SET DEFAULT nextval('public.module_access_requests_id_seq'::regclass);


--
-- Name: msteams_connections id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_connections ALTER COLUMN id SET DEFAULT nextval('public.msteams_connections_id_seq'::regclass);


--
-- Name: msteams_conversation_participants id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_conversation_participants ALTER COLUMN id SET DEFAULT nextval('public.msteams_conversation_participants_id_seq'::regclass);


--
-- Name: msteams_conversations id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_conversations ALTER COLUMN id SET DEFAULT nextval('public.msteams_conversations_id_seq'::regclass);


--
-- Name: msteams_message_attachments id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_message_attachments ALTER COLUMN id SET DEFAULT nextval('public.msteams_message_attachments_id_seq'::regclass);


--
-- Name: msteams_messages id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_messages ALTER COLUMN id SET DEFAULT nextval('public.msteams_messages_id_seq'::regclass);


--
-- Name: msteams_subscriptions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_subscriptions ALTER COLUMN id SET DEFAULT nextval('public.msteams_subscriptions_id_seq'::regclass);


--
-- Name: msteams_threads id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_threads ALTER COLUMN id SET DEFAULT nextval('public.msteams_threads_id_seq'::regclass);


--
-- Name: notification_deliveries id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notification_deliveries ALTER COLUMN id SET DEFAULT nextval('public.notification_deliveries_id_seq'::regclass);


--
-- Name: notifications id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications ALTER COLUMN id SET DEFAULT nextval('public.notifications_id_seq'::regclass);


--
-- Name: oauth_tokens id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oauth_tokens ALTER COLUMN id SET DEFAULT nextval('public.oauth_tokens_id_seq'::regclass);


--
-- Name: org_action_config id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_action_config ALTER COLUMN id SET DEFAULT nextval('public.org_action_config_id_seq'::regclass);


--
-- Name: org_credentials id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_credentials ALTER COLUMN id SET DEFAULT nextval('public.ai_credentials_id_seq'::regclass);


--
-- Name: org_email_domains id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_email_domains ALTER COLUMN id SET DEFAULT nextval('public.org_email_domains_id_seq'::regclass);


--
-- Name: org_functions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_functions ALTER COLUMN id SET DEFAULT nextval('public.org_functions_id_seq'::regclass);


--
-- Name: org_hierarchy id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_hierarchy ALTER COLUMN id SET DEFAULT nextval('public.org_hierarchy_id_seq'::regclass);


--
-- Name: org_integrations id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_integrations ALTER COLUMN id SET DEFAULT nextval('public.org_integrations_id_seq'::regclass);


--
-- Name: org_invitations id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_invitations ALTER COLUMN id SET DEFAULT nextval('public.org_invitations_id_seq'::regclass);


--
-- Name: org_invites id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_invites ALTER COLUMN id SET DEFAULT nextval('public.org_invites_id_seq'::regclass);


--
-- Name: org_roles id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_roles ALTER COLUMN id SET DEFAULT nextval('public.org_roles_id_seq'::regclass);


--
-- Name: org_skill_installs id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_skill_installs ALTER COLUMN id SET DEFAULT nextval('public.org_skill_installs_id_seq'::regclass);


--
-- Name: org_status_labels id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_status_labels ALTER COLUMN id SET DEFAULT nextval('public.org_status_labels_id_seq'::regclass);


--
-- Name: org_storage_accounts id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_storage_accounts ALTER COLUMN id SET DEFAULT nextval('public.org_storage_accounts_id_seq'::regclass);


--
-- Name: organizations id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.organizations ALTER COLUMN id SET DEFAULT nextval('public.organizations_id_seq'::regclass);


--
-- Name: password_reset_tokens id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.password_reset_tokens ALTER COLUMN id SET DEFAULT nextval('public.password_reset_tokens_id_seq'::regclass);


--
-- Name: pipeline_stages id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pipeline_stages ALTER COLUMN id SET DEFAULT nextval('public.pipeline_stages_id_seq'::regclass);


--
-- Name: play_due_date_revisions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_due_date_revisions ALTER COLUMN id SET DEFAULT nextval('public.play_due_date_revisions_id_seq'::regclass);


--
-- Name: play_evidence id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_evidence ALTER COLUMN id SET DEFAULT nextval('public.play_evidence_id_seq'::regclass);


--
-- Name: play_note_attachments id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_note_attachments ALTER COLUMN id SET DEFAULT nextval('public.play_note_attachments_id_seq'::regclass);


--
-- Name: play_notes id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_notes ALTER COLUMN id SET DEFAULT nextval('public.play_notes_id_seq'::regclass);


--
-- Name: playbook_play_roles id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_play_roles ALTER COLUMN id SET DEFAULT nextval('public.playbook_play_roles_id_seq'::regclass);


--
-- Name: playbook_plays id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_plays ALTER COLUMN id SET DEFAULT nextval('public.playbook_plays_id_seq'::regclass);


--
-- Name: playbook_registrations id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_registrations ALTER COLUMN id SET DEFAULT nextval('public.playbook_registrations_id_seq'::regclass);


--
-- Name: playbook_roles id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_roles ALTER COLUMN id SET DEFAULT nextval('public.playbook_roles_id_seq'::regclass);


--
-- Name: playbook_stages id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_stages ALTER COLUMN id SET DEFAULT nextval('public.playbook_stages_id_seq'::regclass);


--
-- Name: playbook_versions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_versions ALTER COLUMN id SET DEFAULT nextval('public.playbook_versions_id_seq'::regclass);


--
-- Name: playbooks id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbooks ALTER COLUMN id SET DEFAULT nextval('public.playbooks_id_seq'::regclass);


--
-- Name: product_catalog id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_catalog ALTER COLUMN id SET DEFAULT nextval('public.product_catalog_id_seq'::regclass);


--
-- Name: product_groups id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_groups ALTER COLUMN id SET DEFAULT nextval('public.product_groups_id_seq'::regclass);


--
-- Name: project_contacts id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_contacts ALTER COLUMN id SET DEFAULT nextval('public.project_contacts_id_seq'::regclass);


--
-- Name: project_folders id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_folders ALTER COLUMN id SET DEFAULT nextval('public.project_folders_id_seq'::regclass);


--
-- Name: project_members id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_members ALTER COLUMN id SET DEFAULT nextval('public.project_members_id_seq'::regclass);


--
-- Name: project_play_assignees id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_assignees ALTER COLUMN id SET DEFAULT nextval('public.project_play_assignees_id_seq'::regclass);


--
-- Name: project_play_instances id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_instances ALTER COLUMN id SET DEFAULT nextval('public.project_play_instances_id_seq'::regclass);


--
-- Name: project_play_status_transitions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_status_transitions ALTER COLUMN id SET DEFAULT nextval('public.project_play_status_transitions_id_seq'::regclass);


--
-- Name: project_play_watchers id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_watchers ALTER COLUMN id SET DEFAULT nextval('public.project_play_watchers_id_seq'::regclass);


--
-- Name: project_stages id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_stages ALTER COLUMN id SET DEFAULT nextval('public.project_stages_id_seq'::regclass);


--
-- Name: project_tab_viewers id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_tab_viewers ALTER COLUMN id SET DEFAULT nextval('public.project_tab_viewers_id_seq'::regclass);


--
-- Name: prompts id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prompts ALTER COLUMN id SET DEFAULT nextval('public.prompts_id_seq'::regclass);


--
-- Name: proposals id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.proposals ALTER COLUMN id SET DEFAULT nextval('public.proposals_id_seq'::regclass);


--
-- Name: prospect_notes id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospect_notes ALTER COLUMN id SET DEFAULT nextval('public.prospect_notes_id_seq'::regclass);


--
-- Name: prospect_phones id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospect_phones ALTER COLUMN id SET DEFAULT nextval('public.prospect_phones_id_seq'::regclass);


--
-- Name: prospecting_actions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_actions ALTER COLUMN id SET DEFAULT nextval('public.prospecting_actions_id_seq'::regclass);


--
-- Name: prospecting_activities id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_activities ALTER COLUMN id SET DEFAULT nextval('public.prospecting_activities_id_seq'::regclass);


--
-- Name: prospecting_campaigns id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_campaigns ALTER COLUMN id SET DEFAULT nextval('public.prospecting_campaigns_id_seq'::regclass);


--
-- Name: prospecting_edit_grants id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_edit_grants ALTER COLUMN id SET DEFAULT nextval('public.prospecting_edit_grants_id_seq'::regclass);


--
-- Name: prospecting_insights id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_insights ALTER COLUMN id SET DEFAULT nextval('public.prospecting_insights_id_seq'::regclass);


--
-- Name: prospecting_metric_daily id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_metric_daily ALTER COLUMN id SET DEFAULT nextval('public.prospecting_metric_daily_id_seq'::regclass);


--
-- Name: prospecting_sender_accounts id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_sender_accounts ALTER COLUMN id SET DEFAULT nextval('public.prospecting_sender_accounts_id_seq'::regclass);


--
-- Name: prospects id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospects ALTER COLUMN id SET DEFAULT nextval('public.prospects_id_seq'::regclass);


--
-- Name: push_subscriptions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.push_subscriptions ALTER COLUMN id SET DEFAULT nextval('public.push_subscriptions_id_seq'::regclass);


--
-- Name: rule_violations id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rule_violations ALTER COLUMN id SET DEFAULT nextval('public.rule_violations_id_seq'::regclass);


--
-- Name: sales_handover_commitment_events id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handover_commitment_events ALTER COLUMN id SET DEFAULT nextval('public.sales_handover_commitment_events_id_seq'::regclass);


--
-- Name: sales_handover_commitments id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handover_commitments ALTER COLUMN id SET DEFAULT nextval('public.sales_handover_commitments_id_seq'::regclass);


--
-- Name: sales_handover_plays id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handover_plays ALTER COLUMN id SET DEFAULT nextval('public.sales_handover_plays_id_seq'::regclass);


--
-- Name: sales_handovers id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handovers ALTER COLUMN id SET DEFAULT nextval('public.sales_handovers_id_seq'::regclass);


--
-- Name: sequence_enrollments id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_enrollments ALTER COLUMN id SET DEFAULT nextval('public.sequence_enrollments_id_seq'::regclass);


--
-- Name: sequence_experiments id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_experiments ALTER COLUMN id SET DEFAULT nextval('public.sequence_experiments_id_seq'::regclass);


--
-- Name: sequence_step_logs id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_step_logs ALTER COLUMN id SET DEFAULT nextval('public.sequence_step_logs_id_seq'::regclass);


--
-- Name: sequence_step_variants id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_step_variants ALTER COLUMN id SET DEFAULT nextval('public.sequence_step_variants_id_seq'::regclass);


--
-- Name: sequence_steps id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_steps ALTER COLUMN id SET DEFAULT nextval('public.sequence_steps_id_seq'::regclass);


--
-- Name: sequences id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequences ALTER COLUMN id SET DEFAULT nextval('public.sequences_id_seq'::regclass);


--
-- Name: sf_activity_log id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sf_activity_log ALTER COLUMN id SET DEFAULT nextval('public.sf_activity_log_id_seq'::regclass);


--
-- Name: signal_defs id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.signal_defs ALTER COLUMN id SET DEFAULT nextval('public.signal_defs_id_seq'::regclass);


--
-- Name: skill_bundles id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.skill_bundles ALTER COLUMN id SET DEFAULT nextval('public.skill_bundles_id_seq'::regclass);


--
-- Name: skill_runs id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.skill_runs ALTER COLUMN id SET DEFAULT nextval('public.skill_runs_id_seq'::regclass);


--
-- Name: sla_tiers id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sla_tiers ALTER COLUMN id SET DEFAULT nextval('public.sla_tiers_id_seq'::regclass);


--
-- Name: storage_files id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.storage_files ALTER COLUMN id SET DEFAULT nextval('public.storage_files_id_seq'::regclass);


--
-- Name: strap_actions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.strap_actions ALTER COLUMN id SET DEFAULT nextval('public.strap_actions_id_seq'::regclass);


--
-- Name: straps id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.straps ALTER COLUMN id SET DEFAULT nextval('public.straps_id_seq'::regclass);


--
-- Name: super_admin_audit_log id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.super_admin_audit_log ALTER COLUMN id SET DEFAULT nextval('public.super_admin_audit_log_id_seq'::regclass);


--
-- Name: super_admins id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.super_admins ALTER COLUMN id SET DEFAULT nextval('public.super_admins_id_seq'::regclass);


--
-- Name: target_profiles id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.target_profiles ALTER COLUMN id SET DEFAULT nextval('public.target_profiles_id_seq'::regclass);


--
-- Name: team_dimensions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.team_dimensions ALTER COLUMN id SET DEFAULT nextval('public.team_dimensions_id_seq'::regclass);


--
-- Name: team_memberships id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.team_memberships ALTER COLUMN id SET DEFAULT nextval('public.team_memberships_id_seq'::regclass);


--
-- Name: teams id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teams ALTER COLUMN id SET DEFAULT nextval('public.teams_id_seq'::regclass);


--
-- Name: tracking_domains id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tracking_domains ALTER COLUMN id SET DEFAULT nextval('public.tracking_domains_id_seq'::regclass);


--
-- Name: user_linkedin_seats id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_linkedin_seats ALTER COLUMN id SET DEFAULT nextval('public.user_linkedin_seats_id_seq'::regclass);


--
-- Name: user_module_access id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_module_access ALTER COLUMN id SET DEFAULT nextval('public.user_module_access_id_seq'::regclass);


--
-- Name: user_prompts id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_prompts ALTER COLUMN id SET DEFAULT nextval('public.user_prompts_id_seq'::regclass);


--
-- Name: users id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users ALTER COLUMN id SET DEFAULT nextval('public.users_id_seq'::regclass);


--
-- Name: whatsapp_capture_requests id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_capture_requests ALTER COLUMN id SET DEFAULT nextval('public.whatsapp_capture_requests_id_seq'::regclass);


--
-- Name: whatsapp_message_costs id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_message_costs ALTER COLUMN id SET DEFAULT nextval('public.whatsapp_message_costs_id_seq'::regclass);


--
-- Name: whatsapp_messages id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_messages ALTER COLUMN id SET DEFAULT nextval('public.whatsapp_messages_id_seq'::regclass);


--
-- Name: whatsapp_rates id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_rates ALTER COLUMN id SET DEFAULT nextval('public.whatsapp_rates_id_seq'::regclass);


--
-- Name: whatsapp_session_group_members id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_session_group_members ALTER COLUMN id SET DEFAULT nextval('public.whatsapp_session_group_members_id_seq'::regclass);


--
-- Name: whatsapp_session_groups id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_session_groups ALTER COLUMN id SET DEFAULT nextval('public.whatsapp_session_groups_id_seq'::regclass);


--
-- Name: whatsapp_sessions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_sessions ALTER COLUMN id SET DEFAULT nextval('public.whatsapp_sessions_id_seq'::regclass);


--
-- Name: whatsapp_template_grants id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_template_grants ALTER COLUMN id SET DEFAULT nextval('public.whatsapp_template_grants_id_seq'::regclass);


--
-- Name: whatsapp_templates id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_templates ALTER COLUMN id SET DEFAULT nextval('public.whatsapp_templates_id_seq'::regclass);


--
-- Name: whatsapp_thread_participants id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_thread_participants ALTER COLUMN id SET DEFAULT nextval('public.whatsapp_thread_participants_id_seq'::regclass);


--
-- Name: whatsapp_threads id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_threads ALTER COLUMN id SET DEFAULT nextval('public.whatsapp_threads_id_seq'::regclass);


--
-- Name: workflow_branches id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workflow_branches ALTER COLUMN id SET DEFAULT nextval('public.workflow_branches_id_seq'::regclass);


--
-- Name: workflow_executions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workflow_executions ALTER COLUMN id SET DEFAULT nextval('public.workflow_executions_id_seq'::regclass);


--
-- Name: workflow_rules id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workflow_rules ALTER COLUMN id SET DEFAULT nextval('public.workflow_rules_id_seq'::regclass);


--
-- Name: workflow_steps id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workflow_steps ALTER COLUMN id SET DEFAULT nextval('public.workflow_steps_id_seq'::regclass);


--
-- Name: workflows id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workflows ALTER COLUMN id SET DEFAULT nextval('public.workflows_id_seq'::regclass);


--
-- Name: account_hierarchy account_hierarchy_org_id_parent_account_id_child_account_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_hierarchy
    ADD CONSTRAINT account_hierarchy_org_id_parent_account_id_child_account_id_key UNIQUE (org_id, parent_account_id, child_account_id);


--
-- Name: account_hierarchy account_hierarchy_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_hierarchy
    ADD CONSTRAINT account_hierarchy_pkey PRIMARY KEY (id);


--
-- Name: account_relationships account_relationships_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_relationships
    ADD CONSTRAINT account_relationships_pkey PRIMARY KEY (id);


--
-- Name: account_team_members account_team_members_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_team_members
    ADD CONSTRAINT account_team_members_pkey PRIMARY KEY (id);


--
-- Name: account_team_members account_team_members_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_team_members
    ADD CONSTRAINT account_team_members_unique UNIQUE (account_team_id, contact_id);


--
-- Name: account_teams account_teams_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_teams
    ADD CONSTRAINT account_teams_pkey PRIMARY KEY (id);


--
-- Name: accounts accounts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_pkey PRIMARY KEY (id);


--
-- Name: action_config action_config_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.action_config
    ADD CONSTRAINT action_config_pkey PRIMARY KEY (id);


--
-- Name: action_suggestions action_suggestions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.action_suggestions
    ADD CONSTRAINT action_suggestions_pkey PRIMARY KEY (id);


--
-- Name: actions actions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.actions
    ADD CONSTRAINT actions_pkey PRIMARY KEY (id);


--
-- Name: activity_inflow_events activity_inflow_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activity_inflow_events
    ADD CONSTRAINT activity_inflow_events_pkey PRIMARY KEY (id);


--
-- Name: agent_proposals agent_proposals_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.agent_proposals
    ADD CONSTRAINT agent_proposals_pkey PRIMARY KEY (id);


--
-- Name: ai_budget_alerts ai_budget_alerts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_budget_alerts
    ADD CONSTRAINT ai_budget_alerts_pkey PRIMARY KEY (org_id, user_id, day);


--
-- Name: org_credentials ai_credentials_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_credentials
    ADD CONSTRAINT ai_credentials_pkey PRIMARY KEY (id);


--
-- Name: ai_kill_switch_log ai_kill_switch_log_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_kill_switch_log
    ADD CONSTRAINT ai_kill_switch_log_pkey PRIMARY KEY (id);


--
-- Name: ai_processing_log ai_processing_log_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_processing_log
    ADD CONSTRAINT ai_processing_log_pkey PRIMARY KEY (id);


--
-- Name: ai_token_usage ai_token_usage_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_token_usage
    ADD CONSTRAINT ai_token_usage_pkey PRIMARY KEY (id);


--
-- Name: ai_user_budgets ai_user_budgets_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_user_budgets
    ADD CONSTRAINT ai_user_budgets_pkey PRIMARY KEY (org_id, user_id);


--
-- Name: baseline_reports baseline_reports_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.baseline_reports
    ADD CONSTRAINT baseline_reports_pkey PRIMARY KEY (id);


--
-- Name: baseline_reports baseline_reports_share_token_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.baseline_reports
    ADD CONSTRAINT baseline_reports_share_token_key UNIQUE (share_token);


--
-- Name: baseline_snapshots baseline_snapshots_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.baseline_snapshots
    ADD CONSTRAINT baseline_snapshots_pkey PRIMARY KEY (id);


--
-- Name: boq_items boq_items_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boq_items
    ADD CONSTRAINT boq_items_pkey PRIMARY KEY (id);


--
-- Name: boq_progress boq_progress_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boq_progress
    ADD CONSTRAINT boq_progress_pkey PRIMARY KEY (id);


--
-- Name: boq_variations boq_variations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boq_variations
    ADD CONSTRAINT boq_variations_pkey PRIMARY KEY (id);


--
-- Name: boqs boqs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boqs
    ADD CONSTRAINT boqs_pkey PRIMARY KEY (id);


--
-- Name: calendar_sync_history calendar_sync_history_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.calendar_sync_history
    ADD CONSTRAINT calendar_sync_history_pkey PRIMARY KEY (id);


--
-- Name: calls calls_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.calls
    ADD CONSTRAINT calls_pkey PRIMARY KEY (id);


--
-- Name: case_notes case_notes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_notes
    ADD CONSTRAINT case_notes_pkey PRIMARY KEY (id);


--
-- Name: case_plays case_plays_case_id_play_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_plays
    ADD CONSTRAINT case_plays_case_id_play_id_key UNIQUE (case_id, play_id);


--
-- Name: case_plays case_plays_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_plays
    ADD CONSTRAINT case_plays_pkey PRIMARY KEY (id);


--
-- Name: case_status_history case_status_history_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_status_history
    ADD CONSTRAINT case_status_history_pkey PRIMARY KEY (id);


--
-- Name: cases cases_org_case_number_uq; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cases
    ADD CONSTRAINT cases_org_case_number_uq UNIQUE (org_id, case_number);


--
-- Name: cases cases_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cases
    ADD CONSTRAINT cases_pkey PRIMARY KEY (id);


--
-- Name: sequence_enrollments chk_se_active_has_due; Type: CHECK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE public.sequence_enrollments
    ADD CONSTRAINT chk_se_active_has_due CHECK ((((status)::text <> 'active'::text) OR (next_step_due IS NOT NULL))) NOT VALID;


--
-- Name: client_activities client_activities_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_activities
    ADD CONSTRAINT client_activities_pkey PRIMARY KEY (id);


--
-- Name: client_portal_users client_portal_users_client_id_email_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_portal_users
    ADD CONSTRAINT client_portal_users_client_id_email_key UNIQUE (client_id, email);


--
-- Name: client_portal_users client_portal_users_invite_token_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_portal_users
    ADD CONSTRAINT client_portal_users_invite_token_key UNIQUE (invite_token);


--
-- Name: client_portal_users client_portal_users_magic_token_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_portal_users
    ADD CONSTRAINT client_portal_users_magic_token_key UNIQUE (magic_token);


--
-- Name: client_portal_users client_portal_users_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_portal_users
    ADD CONSTRAINT client_portal_users_pkey PRIMARY KEY (id);


--
-- Name: client_team_members client_team_members_client_id_user_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_team_members
    ADD CONSTRAINT client_team_members_client_id_user_id_key UNIQUE (client_id, user_id);


--
-- Name: client_team_members client_team_members_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_team_members
    ADD CONSTRAINT client_team_members_pkey PRIMARY KEY (id);


--
-- Name: clients clients_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.clients
    ADD CONSTRAINT clients_pkey PRIMARY KEY (id);


--
-- Name: clients clients_report_token_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.clients
    ADD CONSTRAINT clients_report_token_key UNIQUE (report_token);


--
-- Name: communication_stewards communication_stewards_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.communication_stewards
    ADD CONSTRAINT communication_stewards_pkey PRIMARY KEY (id);


--
-- Name: competitors competitors_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.competitors
    ADD CONSTRAINT competitors_pkey PRIMARY KEY (id);


--
-- Name: connection_job_events connection_job_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.connection_job_events
    ADD CONSTRAINT connection_job_events_pkey PRIMARY KEY (id);


--
-- Name: connection_snapshot_rows connection_snapshot_rows_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.connection_snapshot_rows
    ADD CONSTRAINT connection_snapshot_rows_pkey PRIMARY KEY (id);


--
-- Name: connection_snapshots connection_snapshots_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.connection_snapshots
    ADD CONSTRAINT connection_snapshots_pkey PRIMARY KEY (id);


--
-- Name: contact_activities contact_activities_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contact_activities
    ADD CONSTRAINT contact_activities_pkey PRIMARY KEY (id);


--
-- Name: contact_dotted_lines contact_dotted_lines_org_id_contact_id_dotted_manager_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contact_dotted_lines
    ADD CONSTRAINT contact_dotted_lines_org_id_contact_id_dotted_manager_id_key UNIQUE (org_id, contact_id, dotted_manager_id);


--
-- Name: contact_dotted_lines contact_dotted_lines_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contact_dotted_lines
    ADD CONSTRAINT contact_dotted_lines_pkey PRIMARY KEY (id);


--
-- Name: contact_identities contact_identities_org_id_identity_type_identity_value_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contact_identities
    ADD CONSTRAINT contact_identities_org_id_identity_type_identity_value_key UNIQUE (org_id, identity_type, identity_value);


--
-- Name: contact_identities contact_identities_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contact_identities
    ADD CONSTRAINT contact_identities_pkey PRIMARY KEY (id);


--
-- Name: contact_roles contact_roles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contact_roles
    ADD CONSTRAINT contact_roles_pkey PRIMARY KEY (id);


--
-- Name: contacts contacts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contacts
    ADD CONSTRAINT contacts_pkey PRIMARY KEY (id);


--
-- Name: contract_approval_config contract_approval_config_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_approval_config
    ADD CONSTRAINT contract_approval_config_pkey PRIMARY KEY (id);


--
-- Name: contract_approvals contract_approvals_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_approvals
    ADD CONSTRAINT contract_approvals_pkey PRIMARY KEY (id);


--
-- Name: contract_document_versions contract_document_versions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_document_versions
    ADD CONSTRAINT contract_document_versions_pkey PRIMARY KEY (id);


--
-- Name: contract_events contract_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_events
    ADD CONSTRAINT contract_events_pkey PRIMARY KEY (id);


--
-- Name: contract_play_instances contract_play_instances_contract_id_play_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_play_instances
    ADD CONSTRAINT contract_play_instances_contract_id_play_id_key UNIQUE (contract_id, play_id);


--
-- Name: contract_play_instances contract_play_instances_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_play_instances
    ADD CONSTRAINT contract_play_instances_pkey PRIMARY KEY (id);


--
-- Name: contract_plays contract_plays_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_plays
    ADD CONSTRAINT contract_plays_pkey PRIMARY KEY (id);


--
-- Name: contract_signatories contract_signatories_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_signatories
    ADD CONSTRAINT contract_signatories_pkey PRIMARY KEY (id);


--
-- Name: contract_templates contract_templates_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_templates
    ADD CONSTRAINT contract_templates_pkey PRIMARY KEY (id);


--
-- Name: contract_workflow_config contract_workflow_config_org_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_workflow_config
    ADD CONSTRAINT contract_workflow_config_org_id_key UNIQUE (org_id);


--
-- Name: contract_workflow_config contract_workflow_config_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_workflow_config
    ADD CONSTRAINT contract_workflow_config_pkey PRIMARY KEY (id);


--
-- Name: contracts contracts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contracts
    ADD CONSTRAINT contracts_pkey PRIMARY KEY (id);


--
-- Name: conversation_bindings conversation_bindings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.conversation_bindings
    ADD CONSTRAINT conversation_bindings_pkey PRIMARY KEY (id);


--
-- Name: conversation_project_candidates conversation_project_candidates_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.conversation_project_candidates
    ADD CONSTRAINT conversation_project_candidates_pkey PRIMARY KEY (id);


--
-- Name: conversation_starters conversation_starters_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.conversation_starters
    ADD CONSTRAINT conversation_starters_pkey PRIMARY KEY (id);


--
-- Name: crm_connections crm_connections_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.crm_connections
    ADD CONSTRAINT crm_connections_pkey PRIMARY KEY (id);


--
-- Name: crm_schema_snapshots crm_schema_snapshots_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.crm_schema_snapshots
    ADD CONSTRAINT crm_schema_snapshots_pkey PRIMARY KEY (id);


--
-- Name: custom_field_defs custom_field_defs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.custom_field_defs
    ADD CONSTRAINT custom_field_defs_pkey PRIMARY KEY (id);


--
-- Name: daily_activity_types daily_activity_types_org_id_key_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_activity_types
    ADD CONSTRAINT daily_activity_types_org_id_key_key UNIQUE (org_id, key);


--
-- Name: daily_activity_types daily_activity_types_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_activity_types
    ADD CONSTRAINT daily_activity_types_pkey PRIMARY KEY (id);


--
-- Name: daily_work_entries daily_work_entries_org_id_item_id_entry_date_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_entries
    ADD CONSTRAINT daily_work_entries_org_id_item_id_entry_date_key UNIQUE (org_id, item_id, entry_date);


--
-- Name: daily_work_entries daily_work_entries_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_entries
    ADD CONSTRAINT daily_work_entries_pkey PRIMARY KEY (id);


--
-- Name: daily_work_exceptions daily_work_exceptions_org_id_user_id_exception_date_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_exceptions
    ADD CONSTRAINT daily_work_exceptions_org_id_user_id_exception_date_key UNIQUE (org_id, user_id, exception_date);


--
-- Name: daily_work_exceptions daily_work_exceptions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_exceptions
    ADD CONSTRAINT daily_work_exceptions_pkey PRIMARY KEY (id);


--
-- Name: daily_work_items daily_work_items_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_items
    ADD CONSTRAINT daily_work_items_pkey PRIMARY KEY (id);


--
-- Name: daily_work_move_approvals daily_work_move_approvals_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_approvals
    ADD CONSTRAINT daily_work_move_approvals_pkey PRIMARY KEY (id);


--
-- Name: daily_work_move_batches daily_work_move_batches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_batches
    ADD CONSTRAINT daily_work_move_batches_pkey PRIMARY KEY (id);


--
-- Name: daily_work_move_entries daily_work_move_entries_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_entries
    ADD CONSTRAINT daily_work_move_entries_pkey PRIMARY KEY (id);


--
-- Name: daily_work_move_requests daily_work_move_requests_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_requests
    ADD CONSTRAINT daily_work_move_requests_pkey PRIMARY KEY (id);


--
-- Name: daily_work_schedules daily_work_schedules_org_id_user_id_effective_from_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_schedules
    ADD CONSTRAINT daily_work_schedules_org_id_user_id_effective_from_key UNIQUE (org_id, user_id, effective_from);


--
-- Name: daily_work_schedules daily_work_schedules_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_schedules
    ADD CONSTRAINT daily_work_schedules_pkey PRIMARY KEY (id);


--
-- Name: deal_activities deal_activities_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_activities
    ADD CONSTRAINT deal_activities_pkey PRIMARY KEY (id);


--
-- Name: deal_contacts deal_contacts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_contacts
    ADD CONSTRAINT deal_contacts_pkey PRIMARY KEY (deal_id, contact_id);


--
-- Name: deal_health_config deal_health_config_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_health_config
    ADD CONSTRAINT deal_health_config_pkey PRIMARY KEY (id);


--
-- Name: deal_play_assignees deal_play_assignees_instance_id_user_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_play_assignees
    ADD CONSTRAINT deal_play_assignees_instance_id_user_id_key UNIQUE (instance_id, user_id);


--
-- Name: deal_play_assignees deal_play_assignees_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_play_assignees
    ADD CONSTRAINT deal_play_assignees_pkey PRIMARY KEY (id);


--
-- Name: deal_play_instances deal_play_instances_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_play_instances
    ADD CONSTRAINT deal_play_instances_pkey PRIMARY KEY (id);


--
-- Name: deal_products deal_products_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_products
    ADD CONSTRAINT deal_products_pkey PRIMARY KEY (id);


--
-- Name: deal_stage_history deal_stage_history_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_stage_history
    ADD CONSTRAINT deal_stage_history_pkey PRIMARY KEY (id);


--
-- Name: deal_team_members deal_team_members_deal_id_user_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_team_members
    ADD CONSTRAINT deal_team_members_deal_id_user_id_key UNIQUE (deal_id, user_id);


--
-- Name: deal_team_members deal_team_members_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_team_members
    ADD CONSTRAINT deal_team_members_pkey PRIMARY KEY (id);


--
-- Name: deal_value_history deal_value_history_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_value_history
    ADD CONSTRAINT deal_value_history_pkey PRIMARY KEY (id);


--
-- Name: deals deals_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deals
    ADD CONSTRAINT deals_pkey PRIMARY KEY (id);


--
-- Name: discovered_models discovered_models_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.discovered_models
    ADD CONSTRAINT discovered_models_pkey PRIMARY KEY (id);


--
-- Name: discovered_models discovered_models_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.discovered_models
    ADD CONSTRAINT discovered_models_unique UNIQUE (provider, model_id);


--
-- Name: domain_health_daily domain_health_daily_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.domain_health_daily
    ADD CONSTRAINT domain_health_daily_pkey PRIMARY KEY (id);


--
-- Name: email_delivery_events email_delivery_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.email_delivery_events
    ADD CONSTRAINT email_delivery_events_pkey PRIMARY KEY (id);


--
-- Name: email_engagement_events email_engagement_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.email_engagement_events
    ADD CONSTRAINT email_engagement_events_pkey PRIMARY KEY (id);


--
-- Name: email_filter_log email_filter_log_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.email_filter_log
    ADD CONSTRAINT email_filter_log_pkey PRIMARY KEY (id);


--
-- Name: email_sync_history email_sync_history_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.email_sync_history
    ADD CONSTRAINT email_sync_history_pkey PRIMARY KEY (id);


--
-- Name: email_threads email_threads_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.email_threads
    ADD CONSTRAINT email_threads_pkey PRIMARY KEY (id);


--
-- Name: emails emails_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.emails
    ADD CONSTRAINT emails_pkey PRIMARY KEY (id);


--
-- Name: enrichment_credit_log enrichment_credit_log_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.enrichment_credit_log
    ADD CONSTRAINT enrichment_credit_log_pkey PRIMARY KEY (id);


--
-- Name: entity_custom_fields entity_custom_fields_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.entity_custom_fields
    ADD CONSTRAINT entity_custom_fields_pkey PRIMARY KEY (id);


--
-- Name: entity_signals entity_signals_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.entity_signals
    ADD CONSTRAINT entity_signals_pkey PRIMARY KEY (id);


--
-- Name: holiday_calendar_dates holiday_calendar_dates_calendar_id_holiday_date_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holiday_calendar_dates
    ADD CONSTRAINT holiday_calendar_dates_calendar_id_holiday_date_key UNIQUE (calendar_id, holiday_date);


--
-- Name: holiday_calendar_dates holiday_calendar_dates_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holiday_calendar_dates
    ADD CONSTRAINT holiday_calendar_dates_pkey PRIMARY KEY (id);


--
-- Name: holiday_calendars holiday_calendars_org_id_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holiday_calendars
    ADD CONSTRAINT holiday_calendars_org_id_name_key UNIQUE (org_id, name);


--
-- Name: holiday_calendars holiday_calendars_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holiday_calendars
    ADD CONSTRAINT holiday_calendars_pkey PRIMARY KEY (id);


--
-- Name: linkedin_connections linkedin_connections_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.linkedin_connections
    ADD CONSTRAINT linkedin_connections_pkey PRIMARY KEY (id);


--
-- Name: linkedin_message_events linkedin_message_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.linkedin_message_events
    ADD CONSTRAINT linkedin_message_events_pkey PRIMARY KEY (id);


--
-- Name: linkedin_profiles linkedin_profiles_org_slug_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.linkedin_profiles
    ADD CONSTRAINT linkedin_profiles_org_slug_unique UNIQUE (org_id, linkedin_slug);


--
-- Name: linkedin_profiles linkedin_profiles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.linkedin_profiles
    ADD CONSTRAINT linkedin_profiles_pkey PRIMARY KEY (id);


--
-- Name: list_signal_mappings list_signal_mappings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.list_signal_mappings
    ADD CONSTRAINT list_signal_mappings_pkey PRIMARY KEY (id);


--
-- Name: meeting_attendees meeting_attendees_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meeting_attendees
    ADD CONSTRAINT meeting_attendees_pkey PRIMARY KEY (meeting_id, contact_id);


--
-- Name: meeting_transcripts meeting_transcripts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meeting_transcripts
    ADD CONSTRAINT meeting_transcripts_pkey PRIMARY KEY (id);


--
-- Name: meetings meetings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meetings
    ADD CONSTRAINT meetings_pkey PRIMARY KEY (id);


--
-- Name: merged_contacts_archive merged_contacts_archive_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merged_contacts_archive
    ADD CONSTRAINT merged_contacts_archive_pkey PRIMARY KEY (id);


--
-- Name: module_access_requests module_access_requests_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.module_access_requests
    ADD CONSTRAINT module_access_requests_pkey PRIMARY KEY (id);


--
-- Name: msteams_connections msteams_connections_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_connections
    ADD CONSTRAINT msteams_connections_pkey PRIMARY KEY (id);


--
-- Name: msteams_conversation_participants msteams_conversation_participants_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_conversation_participants
    ADD CONSTRAINT msteams_conversation_participants_pkey PRIMARY KEY (id);


--
-- Name: msteams_conversations msteams_conversations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_conversations
    ADD CONSTRAINT msteams_conversations_pkey PRIMARY KEY (id);


--
-- Name: msteams_message_attachments msteams_message_attachments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_message_attachments
    ADD CONSTRAINT msteams_message_attachments_pkey PRIMARY KEY (id);


--
-- Name: msteams_messages msteams_messages_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_messages
    ADD CONSTRAINT msteams_messages_pkey PRIMARY KEY (id);


--
-- Name: msteams_subscriptions msteams_subscriptions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_subscriptions
    ADD CONSTRAINT msteams_subscriptions_pkey PRIMARY KEY (id);


--
-- Name: msteams_threads msteams_threads_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_threads
    ADD CONSTRAINT msteams_threads_pkey PRIMARY KEY (id);


--
-- Name: notification_deliveries notification_deliveries_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notification_deliveries
    ADD CONSTRAINT notification_deliveries_pkey PRIMARY KEY (id);


--
-- Name: notifications notifications_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications
    ADD CONSTRAINT notifications_pkey PRIMARY KEY (id);


--
-- Name: oauth_tokens oauth_tokens_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oauth_tokens
    ADD CONSTRAINT oauth_tokens_pkey PRIMARY KEY (id);


--
-- Name: oauth_tokens oauth_tokens_user_id_provider_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oauth_tokens
    ADD CONSTRAINT oauth_tokens_user_id_provider_key UNIQUE (user_id, provider);


--
-- Name: org_action_config org_action_config_org_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_action_config
    ADD CONSTRAINT org_action_config_org_id_key UNIQUE (org_id);


--
-- Name: org_action_config org_action_config_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_action_config
    ADD CONSTRAINT org_action_config_pkey PRIMARY KEY (id);


--
-- Name: org_email_domains org_email_domains_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_email_domains
    ADD CONSTRAINT org_email_domains_pkey PRIMARY KEY (id);


--
-- Name: org_functions org_functions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_functions
    ADD CONSTRAINT org_functions_pkey PRIMARY KEY (id);


--
-- Name: org_hierarchy org_hierarchy_org_user_reports_to_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_hierarchy
    ADD CONSTRAINT org_hierarchy_org_user_reports_to_key UNIQUE (org_id, user_id, reports_to);


--
-- Name: org_hierarchy org_hierarchy_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_hierarchy
    ADD CONSTRAINT org_hierarchy_pkey PRIMARY KEY (id);


--
-- Name: org_integrations org_integrations_org_id_integration_type_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_integrations
    ADD CONSTRAINT org_integrations_org_id_integration_type_key UNIQUE (org_id, integration_type);


--
-- Name: org_integrations org_integrations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_integrations
    ADD CONSTRAINT org_integrations_pkey PRIMARY KEY (id);


--
-- Name: org_invitations org_invitations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_invitations
    ADD CONSTRAINT org_invitations_pkey PRIMARY KEY (id);


--
-- Name: org_invitations org_invitations_token_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_invitations
    ADD CONSTRAINT org_invitations_token_key UNIQUE (token);


--
-- Name: org_invites org_invites_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_invites
    ADD CONSTRAINT org_invites_pkey PRIMARY KEY (id);


--
-- Name: org_invites org_invites_token_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_invites
    ADD CONSTRAINT org_invites_token_key UNIQUE (token);


--
-- Name: org_roles org_roles_org_id_key_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_roles
    ADD CONSTRAINT org_roles_org_id_key_key UNIQUE (org_id, key);


--
-- Name: org_roles org_roles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_roles
    ADD CONSTRAINT org_roles_pkey PRIMARY KEY (id);


--
-- Name: org_skill_installs org_skill_installs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_skill_installs
    ADD CONSTRAINT org_skill_installs_pkey PRIMARY KEY (id);


--
-- Name: org_slack_installs org_slack_installs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_slack_installs
    ADD CONSTRAINT org_slack_installs_pkey PRIMARY KEY (org_id);


--
-- Name: org_status_labels org_status_labels_org_id_entity_class_canonical_status_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_status_labels
    ADD CONSTRAINT org_status_labels_org_id_entity_class_canonical_status_key UNIQUE (org_id, entity_class, canonical_status);


--
-- Name: org_status_labels org_status_labels_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_status_labels
    ADD CONSTRAINT org_status_labels_pkey PRIMARY KEY (id);


--
-- Name: org_storage_accounts org_storage_accounts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_storage_accounts
    ADD CONSTRAINT org_storage_accounts_pkey PRIMARY KEY (id);


--
-- Name: org_twilio_accounts org_twilio_accounts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_twilio_accounts
    ADD CONSTRAINT org_twilio_accounts_pkey PRIMARY KEY (org_id);


--
-- Name: org_users org_users_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_users
    ADD CONSTRAINT org_users_pkey PRIMARY KEY (org_id, user_id);


--
-- Name: org_whatsapp_accounts org_whatsapp_accounts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_whatsapp_accounts
    ADD CONSTRAINT org_whatsapp_accounts_pkey PRIMARY KEY (org_id);


--
-- Name: organizations organizations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.organizations
    ADD CONSTRAINT organizations_pkey PRIMARY KEY (id);


--
-- Name: organizations organizations_slug_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.organizations
    ADD CONSTRAINT organizations_slug_key UNIQUE (slug);


--
-- Name: password_reset_tokens password_reset_tokens_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.password_reset_tokens
    ADD CONSTRAINT password_reset_tokens_pkey PRIMARY KEY (id);


--
-- Name: password_reset_tokens password_reset_tokens_token_hash_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.password_reset_tokens
    ADD CONSTRAINT password_reset_tokens_token_hash_key UNIQUE (token_hash);


--
-- Name: pipeline_stages pipeline_stages_org_id_pipeline_key_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pipeline_stages
    ADD CONSTRAINT pipeline_stages_org_id_pipeline_key_key UNIQUE (org_id, pipeline, key);


--
-- Name: pipeline_stages pipeline_stages_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pipeline_stages
    ADD CONSTRAINT pipeline_stages_pkey PRIMARY KEY (id);


--
-- Name: platform_esign_tokens platform_esign_tokens_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.platform_esign_tokens
    ADD CONSTRAINT platform_esign_tokens_pkey PRIMARY KEY (provider);


--
-- Name: platform_settings platform_settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.platform_settings
    ADD CONSTRAINT platform_settings_pkey PRIMARY KEY (key);


--
-- Name: play_due_date_revisions play_due_date_revisions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_due_date_revisions
    ADD CONSTRAINT play_due_date_revisions_pkey PRIMARY KEY (id);


--
-- Name: play_evidence play_evidence_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_evidence
    ADD CONSTRAINT play_evidence_pkey PRIMARY KEY (id);


--
-- Name: play_note_attachments play_note_attachments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_note_attachments
    ADD CONSTRAINT play_note_attachments_pkey PRIMARY KEY (id);


--
-- Name: play_notes play_notes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_notes
    ADD CONSTRAINT play_notes_pkey PRIMARY KEY (id);


--
-- Name: playbook_play_roles playbook_play_roles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_play_roles
    ADD CONSTRAINT playbook_play_roles_pkey PRIMARY KEY (id);


--
-- Name: playbook_play_roles playbook_play_roles_play_id_role_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_play_roles
    ADD CONSTRAINT playbook_play_roles_play_id_role_id_key UNIQUE (play_id, role_id);


--
-- Name: playbook_plays playbook_plays_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_plays
    ADD CONSTRAINT playbook_plays_pkey PRIMARY KEY (id);


--
-- Name: playbook_registrations playbook_registrations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_registrations
    ADD CONSTRAINT playbook_registrations_pkey PRIMARY KEY (id);


--
-- Name: playbook_roles playbook_roles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_roles
    ADD CONSTRAINT playbook_roles_pkey PRIMARY KEY (id);


--
-- Name: playbook_roles playbook_roles_playbook_id_role_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_roles
    ADD CONSTRAINT playbook_roles_playbook_id_role_id_key UNIQUE (playbook_id, role_id);


--
-- Name: playbook_stages playbook_stages_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_stages
    ADD CONSTRAINT playbook_stages_pkey PRIMARY KEY (id);


--
-- Name: playbook_stages playbook_stages_playbook_id_key_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_stages
    ADD CONSTRAINT playbook_stages_playbook_id_key_key UNIQUE (playbook_id, key);


--
-- Name: playbook_teams playbook_teams_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_teams
    ADD CONSTRAINT playbook_teams_pkey PRIMARY KEY (playbook_id, team_id);


--
-- Name: playbook_user_access playbook_user_access_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_user_access
    ADD CONSTRAINT playbook_user_access_pkey PRIMARY KEY (playbook_id, user_id);


--
-- Name: playbook_versions playbook_versions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_versions
    ADD CONSTRAINT playbook_versions_pkey PRIMARY KEY (id);


--
-- Name: playbook_versions playbook_versions_playbook_id_version_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_versions
    ADD CONSTRAINT playbook_versions_playbook_id_version_number_key UNIQUE (playbook_id, version_number);


--
-- Name: playbooks playbooks_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbooks
    ADD CONSTRAINT playbooks_pkey PRIMARY KEY (id);


--
-- Name: product_catalog product_catalog_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_catalog
    ADD CONSTRAINT product_catalog_pkey PRIMARY KEY (id);


--
-- Name: product_groups product_groups_org_id_parent_id_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_groups
    ADD CONSTRAINT product_groups_org_id_parent_id_name_key UNIQUE (org_id, parent_id, name);


--
-- Name: product_groups product_groups_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_groups
    ADD CONSTRAINT product_groups_pkey PRIMARY KEY (id);


--
-- Name: project_contacts project_contacts_context_type_context_id_contact_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_contacts
    ADD CONSTRAINT project_contacts_context_type_context_id_contact_id_key UNIQUE (context_type, context_id, contact_id);


--
-- Name: project_contacts project_contacts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_contacts
    ADD CONSTRAINT project_contacts_pkey PRIMARY KEY (id);


--
-- Name: project_folders project_folders_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_folders
    ADD CONSTRAINT project_folders_pkey PRIMARY KEY (id);


--
-- Name: project_members project_members_context_type_context_id_user_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_members
    ADD CONSTRAINT project_members_context_type_context_id_user_id_key UNIQUE (context_type, context_id, user_id);


--
-- Name: project_members project_members_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_members
    ADD CONSTRAINT project_members_pkey PRIMARY KEY (id);


--
-- Name: project_play_assignees project_play_assignees_instance_id_user_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_assignees
    ADD CONSTRAINT project_play_assignees_instance_id_user_id_key UNIQUE (instance_id, user_id);


--
-- Name: project_play_assignees project_play_assignees_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_assignees
    ADD CONSTRAINT project_play_assignees_pkey PRIMARY KEY (id);


--
-- Name: project_play_instances project_play_instances_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_instances
    ADD CONSTRAINT project_play_instances_pkey PRIMARY KEY (id);


--
-- Name: project_play_status_transitions project_play_status_transitions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_status_transitions
    ADD CONSTRAINT project_play_status_transitions_pkey PRIMARY KEY (id);


--
-- Name: project_play_watchers project_play_watchers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_watchers
    ADD CONSTRAINT project_play_watchers_pkey PRIMARY KEY (id);


--
-- Name: project_stages project_stages_handover_key_uniq; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_stages
    ADD CONSTRAINT project_stages_handover_key_uniq UNIQUE (handover_id, key);


--
-- Name: project_stages project_stages_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_stages
    ADD CONSTRAINT project_stages_pkey PRIMARY KEY (id);


--
-- Name: project_tab_viewers project_tab_viewers_handover_id_tab_key_user_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_tab_viewers
    ADD CONSTRAINT project_tab_viewers_handover_id_tab_key_user_id_key UNIQUE (handover_id, tab_key, user_id);


--
-- Name: project_tab_viewers project_tab_viewers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_tab_viewers
    ADD CONSTRAINT project_tab_viewers_pkey PRIMARY KEY (id);


--
-- Name: prompts prompts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prompts
    ADD CONSTRAINT prompts_pkey PRIMARY KEY (id);


--
-- Name: proposals proposals_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.proposals
    ADD CONSTRAINT proposals_pkey PRIMARY KEY (id);


--
-- Name: prospect_notes prospect_notes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospect_notes
    ADD CONSTRAINT prospect_notes_pkey PRIMARY KEY (id);


--
-- Name: prospect_phones prospect_phones_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospect_phones
    ADD CONSTRAINT prospect_phones_pkey PRIMARY KEY (id);


--
-- Name: prospecting_actions prospecting_actions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_actions
    ADD CONSTRAINT prospecting_actions_pkey PRIMARY KEY (id);


--
-- Name: prospecting_activities prospecting_activities_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_activities
    ADD CONSTRAINT prospecting_activities_pkey PRIMARY KEY (id);


--
-- Name: prospecting_campaigns prospecting_campaigns_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_campaigns
    ADD CONSTRAINT prospecting_campaigns_pkey PRIMARY KEY (id);


--
-- Name: prospecting_edit_grants prospecting_edit_grants_org_id_owner_id_manager_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_edit_grants
    ADD CONSTRAINT prospecting_edit_grants_org_id_owner_id_manager_id_key UNIQUE (org_id, owner_id, manager_id);


--
-- Name: prospecting_edit_grants prospecting_edit_grants_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_edit_grants
    ADD CONSTRAINT prospecting_edit_grants_pkey PRIMARY KEY (id);


--
-- Name: prospecting_insights prospecting_insights_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_insights
    ADD CONSTRAINT prospecting_insights_pkey PRIMARY KEY (id);


--
-- Name: prospecting_metric_daily prospecting_metric_daily_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_metric_daily
    ADD CONSTRAINT prospecting_metric_daily_pkey PRIMARY KEY (id);


--
-- Name: prospecting_sender_accounts prospecting_sender_accounts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_sender_accounts
    ADD CONSTRAINT prospecting_sender_accounts_pkey PRIMARY KEY (id);


--
-- Name: prospects prospects_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospects
    ADD CONSTRAINT prospects_pkey PRIMARY KEY (id);


--
-- Name: push_subscriptions push_subscriptions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.push_subscriptions
    ADD CONSTRAINT push_subscriptions_pkey PRIMARY KEY (id);


--
-- Name: rule_violations rule_violations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rule_violations
    ADD CONSTRAINT rule_violations_pkey PRIMARY KEY (id);


--
-- Name: sales_handover_commitment_events sales_handover_commitment_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handover_commitment_events
    ADD CONSTRAINT sales_handover_commitment_events_pkey PRIMARY KEY (id);


--
-- Name: sales_handover_commitments sales_handover_commitments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handover_commitments
    ADD CONSTRAINT sales_handover_commitments_pkey PRIMARY KEY (id);


--
-- Name: sales_handover_plays sales_handover_plays_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handover_plays
    ADD CONSTRAINT sales_handover_plays_pkey PRIMARY KEY (id);


--
-- Name: sales_handover_plays sales_handover_plays_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handover_plays
    ADD CONSTRAINT sales_handover_plays_unique UNIQUE (handover_id, play_instance_id);


--
-- Name: sales_handovers sales_handovers_deal_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handovers
    ADD CONSTRAINT sales_handovers_deal_unique UNIQUE (deal_id);


--
-- Name: sales_handovers sales_handovers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handovers
    ADD CONSTRAINT sales_handovers_pkey PRIMARY KEY (id);


--
-- Name: sequence_enrollments sequence_enrollments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_enrollments
    ADD CONSTRAINT sequence_enrollments_pkey PRIMARY KEY (id);


--
-- Name: sequence_enrollments sequence_enrollments_sequence_id_prospect_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_enrollments
    ADD CONSTRAINT sequence_enrollments_sequence_id_prospect_id_key UNIQUE (sequence_id, prospect_id);


--
-- Name: sequence_experiments sequence_experiments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_experiments
    ADD CONSTRAINT sequence_experiments_pkey PRIMARY KEY (id);


--
-- Name: sequence_step_logs sequence_step_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_step_logs
    ADD CONSTRAINT sequence_step_logs_pkey PRIMARY KEY (id);


--
-- Name: sequence_step_variants sequence_step_variants_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_step_variants
    ADD CONSTRAINT sequence_step_variants_pkey PRIMARY KEY (id);


--
-- Name: sequence_steps sequence_steps_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_steps
    ADD CONSTRAINT sequence_steps_pkey PRIMARY KEY (id);


--
-- Name: sequence_steps sequence_steps_sequence_id_step_order_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_steps
    ADD CONSTRAINT sequence_steps_sequence_id_step_order_key UNIQUE (sequence_id, step_order) DEFERRABLE INITIALLY DEFERRED;


--
-- Name: sequences sequences_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequences
    ADD CONSTRAINT sequences_pkey PRIMARY KEY (id);


--
-- Name: sf_activity_log sf_activity_log_org_id_sf_object_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sf_activity_log
    ADD CONSTRAINT sf_activity_log_org_id_sf_object_id_key UNIQUE (org_id, sf_object_id);


--
-- Name: sf_activity_log sf_activity_log_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sf_activity_log
    ADD CONSTRAINT sf_activity_log_pkey PRIMARY KEY (id);


--
-- Name: signal_defs signal_defs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.signal_defs
    ADD CONSTRAINT signal_defs_pkey PRIMARY KEY (id);


--
-- Name: skill_bundles skill_bundles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.skill_bundles
    ADD CONSTRAINT skill_bundles_pkey PRIMARY KEY (id);


--
-- Name: skill_prompt_versions skill_prompt_versions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.skill_prompt_versions
    ADD CONSTRAINT skill_prompt_versions_pkey PRIMARY KEY (hash);


--
-- Name: skill_runs skill_runs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.skill_runs
    ADD CONSTRAINT skill_runs_pkey PRIMARY KEY (id);


--
-- Name: sla_tiers sla_tiers_org_id_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sla_tiers
    ADD CONSTRAINT sla_tiers_org_id_name_key UNIQUE (org_id, name);


--
-- Name: sla_tiers sla_tiers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sla_tiers
    ADD CONSTRAINT sla_tiers_pkey PRIMARY KEY (id);


--
-- Name: storage_files storage_files_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.storage_files
    ADD CONSTRAINT storage_files_pkey PRIMARY KEY (id);


--
-- Name: strap_actions strap_actions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.strap_actions
    ADD CONSTRAINT strap_actions_pkey PRIMARY KEY (id);


--
-- Name: strap_actions strap_actions_strap_id_action_table_action_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.strap_actions
    ADD CONSTRAINT strap_actions_strap_id_action_table_action_id_key UNIQUE (strap_id, action_table, action_id);


--
-- Name: straps straps_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.straps
    ADD CONSTRAINT straps_pkey PRIMARY KEY (id);


--
-- Name: super_admin_audit_log super_admin_audit_log_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.super_admin_audit_log
    ADD CONSTRAINT super_admin_audit_log_pkey PRIMARY KEY (id);


--
-- Name: super_admins super_admins_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.super_admins
    ADD CONSTRAINT super_admins_pkey PRIMARY KEY (id);


--
-- Name: super_admins super_admins_user_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.super_admins
    ADD CONSTRAINT super_admins_user_id_key UNIQUE (user_id);


--
-- Name: target_profiles target_profiles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.target_profiles
    ADD CONSTRAINT target_profiles_pkey PRIMARY KEY (id);


--
-- Name: team_dimensions team_dimensions_org_key_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.team_dimensions
    ADD CONSTRAINT team_dimensions_org_key_unique UNIQUE (org_id, key);


--
-- Name: team_dimensions team_dimensions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.team_dimensions
    ADD CONSTRAINT team_dimensions_pkey PRIMARY KEY (id);


--
-- Name: team_memberships team_memberships_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.team_memberships
    ADD CONSTRAINT team_memberships_pkey PRIMARY KEY (id);


--
-- Name: teams teams_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teams
    ADD CONSTRAINT teams_pkey PRIMARY KEY (id);


--
-- Name: tracking_domains tracking_domains_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tracking_domains
    ADD CONSTRAINT tracking_domains_pkey PRIMARY KEY (id);


--
-- Name: account_relationships uq_account_relationships; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_relationships
    ADD CONSTRAINT uq_account_relationships UNIQUE (org_id, account_id, relationship);


--
-- Name: contact_roles uq_contact_roles; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contact_roles
    ADD CONSTRAINT uq_contact_roles UNIQUE (org_id, side, key);


--
-- Name: conversation_bindings uq_conv_binding; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.conversation_bindings
    ADD CONSTRAINT uq_conv_binding UNIQUE (org_id, channel, thread_ref);


--
-- Name: conversation_project_candidates uq_conv_candidate; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.conversation_project_candidates
    ADD CONSTRAINT uq_conv_candidate UNIQUE (binding_id, handover_id);


--
-- Name: deal_health_config uq_deal_health_config_user_org; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_health_config
    ADD CONSTRAINT uq_deal_health_config_user_org UNIQUE (user_id, org_id);


--
-- Name: daily_work_move_approvals uq_dwma_batch_handover; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_approvals
    ADD CONSTRAINT uq_dwma_batch_handover UNIQUE (batch_id, handover_id);


--
-- Name: daily_work_move_batches uq_dwmb_id_request; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_batches
    ADD CONSTRAINT uq_dwmb_id_request UNIQUE (id, request_id);


--
-- Name: daily_work_move_batches uq_dwmb_request_batch_no; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_batches
    ADD CONSTRAINT uq_dwmb_request_batch_no UNIQUE (request_id, batch_no);


--
-- Name: email_threads uq_email_threads; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.email_threads
    ADD CONSTRAINT uq_email_threads UNIQUE (org_id, conversation_id);


--
-- Name: msteams_connections uq_msteams_connection_user; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_connections
    ADD CONSTRAINT uq_msteams_connection_user UNIQUE (org_id, user_id);


--
-- Name: msteams_subscriptions uq_msteams_subscription_graph; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_subscriptions
    ADD CONSTRAINT uq_msteams_subscription_graph UNIQUE (subscription_id);


--
-- Name: org_skill_installs uq_org_skill_installs; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_skill_installs
    ADD CONSTRAINT uq_org_skill_installs UNIQUE (org_id, skill_name);


--
-- Name: org_storage_accounts uq_org_storage_accounts; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_storage_accounts
    ADD CONSTRAINT uq_org_storage_accounts UNIQUE (org_id, provider);


--
-- Name: project_folders uq_project_folders_folder; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_folders
    ADD CONSTRAINT uq_project_folders_folder UNIQUE (org_id, provider, folder_id);


--
-- Name: push_subscriptions uq_push_subscriptions_endpoint; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.push_subscriptions
    ADD CONSTRAINT uq_push_subscriptions_endpoint UNIQUE (endpoint);


--
-- Name: storage_files uq_storage_file_deal; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.storage_files
    ADD CONSTRAINT uq_storage_file_deal UNIQUE (user_id, provider, provider_file_id, deal_id);


--
-- Name: team_memberships uq_team_memberships_user_team; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.team_memberships
    ADD CONSTRAINT uq_team_memberships_user_team UNIQUE (user_id, team_id);


--
-- Name: teams uq_teams_org_dimension_name; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teams
    ADD CONSTRAINT uq_teams_org_dimension_name UNIQUE (org_id, dimension, name);


--
-- Name: user_linkedin_seats user_linkedin_seats_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_linkedin_seats
    ADD CONSTRAINT user_linkedin_seats_pkey PRIMARY KEY (id);


--
-- Name: user_module_access user_module_access_org_id_user_id_module_key_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_module_access
    ADD CONSTRAINT user_module_access_org_id_user_id_module_key_key UNIQUE (org_id, user_id, module_key);


--
-- Name: user_module_access user_module_access_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_module_access
    ADD CONSTRAINT user_module_access_pkey PRIMARY KEY (id);


--
-- Name: user_preferences user_preferences_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_preferences
    ADD CONSTRAINT user_preferences_pkey PRIMARY KEY (user_id, org_id);


--
-- Name: user_prompts user_prompts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_prompts
    ADD CONSTRAINT user_prompts_pkey PRIMARY KEY (id);


--
-- Name: users users_email_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_email_key UNIQUE (email);


--
-- Name: users users_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (id);


--
-- Name: whatsapp_billing_config whatsapp_billing_config_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_billing_config
    ADD CONSTRAINT whatsapp_billing_config_pkey PRIMARY KEY (org_id);


--
-- Name: whatsapp_capture_requests whatsapp_capture_requests_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_capture_requests
    ADD CONSTRAINT whatsapp_capture_requests_pkey PRIMARY KEY (id);


--
-- Name: whatsapp_message_costs whatsapp_message_costs_org_id_wa_message_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_message_costs
    ADD CONSTRAINT whatsapp_message_costs_org_id_wa_message_id_key UNIQUE (org_id, wa_message_id);


--
-- Name: whatsapp_message_costs whatsapp_message_costs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_message_costs
    ADD CONSTRAINT whatsapp_message_costs_pkey PRIMARY KEY (id);


--
-- Name: whatsapp_messages whatsapp_messages_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_messages
    ADD CONSTRAINT whatsapp_messages_pkey PRIMARY KEY (id);


--
-- Name: whatsapp_rates whatsapp_rates_category_country_effective_from_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_rates
    ADD CONSTRAINT whatsapp_rates_category_country_effective_from_key UNIQUE (category, country, effective_from);


--
-- Name: whatsapp_rates whatsapp_rates_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_rates
    ADD CONSTRAINT whatsapp_rates_pkey PRIMARY KEY (id);


--
-- Name: whatsapp_session_auth whatsapp_session_auth_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_session_auth
    ADD CONSTRAINT whatsapp_session_auth_pkey PRIMARY KEY (session_id, key_id);


--
-- Name: whatsapp_session_group_members whatsapp_session_group_members_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_session_group_members
    ADD CONSTRAINT whatsapp_session_group_members_pkey PRIMARY KEY (id);


--
-- Name: whatsapp_session_groups whatsapp_session_groups_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_session_groups
    ADD CONSTRAINT whatsapp_session_groups_pkey PRIMARY KEY (id);


--
-- Name: whatsapp_sessions whatsapp_sessions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_sessions
    ADD CONSTRAINT whatsapp_sessions_pkey PRIMARY KEY (id);


--
-- Name: whatsapp_template_grants whatsapp_template_grants_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_template_grants
    ADD CONSTRAINT whatsapp_template_grants_pkey PRIMARY KEY (id);


--
-- Name: whatsapp_template_grants whatsapp_template_grants_template_id_user_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_template_grants
    ADD CONSTRAINT whatsapp_template_grants_template_id_user_id_key UNIQUE (template_id, user_id);


--
-- Name: whatsapp_templates whatsapp_templates_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_templates
    ADD CONSTRAINT whatsapp_templates_pkey PRIMARY KEY (id);


--
-- Name: whatsapp_thread_participants whatsapp_thread_participants_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_thread_participants
    ADD CONSTRAINT whatsapp_thread_participants_pkey PRIMARY KEY (id);


--
-- Name: whatsapp_threads whatsapp_threads_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_threads
    ADD CONSTRAINT whatsapp_threads_pkey PRIMARY KEY (id);


--
-- Name: workflow_branches workflow_branches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workflow_branches
    ADD CONSTRAINT workflow_branches_pkey PRIMARY KEY (id);


--
-- Name: workflow_executions workflow_executions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workflow_executions
    ADD CONSTRAINT workflow_executions_pkey PRIMARY KEY (id);


--
-- Name: workflow_rules workflow_rules_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workflow_rules
    ADD CONSTRAINT workflow_rules_pkey PRIMARY KEY (id);


--
-- Name: workflow_steps workflow_steps_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workflow_steps
    ADD CONSTRAINT workflow_steps_pkey PRIMARY KEY (id);


--
-- Name: workflows workflows_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workflows
    ADD CONSTRAINT workflows_pkey PRIMARY KEY (id);


--
-- Name: internal_domains internal_domains_pkey; Type: CONSTRAINT; Schema: stg; Owner: -
--

ALTER TABLE ONLY stg.internal_domains
    ADD CONSTRAINT internal_domains_pkey PRIMARY KEY (domain);


--
-- Name: map_user map_user_pkey; Type: CONSTRAINT; Schema: stg; Owner: -
--

ALTER TABLE ONLY stg.map_user
    ADD CONSTRAINT map_user_pkey PRIMARY KEY (pg_user_id);


--
-- Name: pavan_account_ids pavan_account_ids_pkey; Type: CONSTRAINT; Schema: stg; Owner: -
--

ALTER TABLE ONLY stg.pavan_account_ids
    ADD CONSTRAINT pavan_account_ids_pkey PRIMARY KEY (mongo_id);


--
-- Name: pavan_contact_ids pavan_contact_ids_pkey; Type: CONSTRAINT; Schema: stg; Owner: -
--

ALTER TABLE ONLY stg.pavan_contact_ids
    ADD CONSTRAINT pavan_contact_ids_pkey PRIMARY KEY (mongo_id);


--
-- Name: user_addresses user_addresses_batch_address_key; Type: CONSTRAINT; Schema: stg; Owner: -
--

ALTER TABLE ONLY stg.user_addresses
    ADD CONSTRAINT user_addresses_batch_address_key UNIQUE (batch, address);


--
-- Name: ai_credentials_org_provider_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX ai_credentials_org_provider_idx ON public.org_credentials USING btree (org_id, provider) WHERE ((user_id IS NULL) AND (status = 'active'::text));


--
-- Name: ai_credentials_unique_active; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX ai_credentials_unique_active ON public.org_credentials USING btree (org_id, COALESCE(user_id, 0), provider) WHERE (status = 'active'::text);


--
-- Name: ai_credentials_user_provider_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX ai_credentials_user_provider_idx ON public.org_credentials USING btree (org_id, user_id, provider) WHERE ((user_id IS NOT NULL) AND (status = 'active'::text));


--
-- Name: ai_token_usage_billing_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX ai_token_usage_billing_idx ON public.ai_token_usage USING btree (org_id, key_source, created_at);


--
-- Name: deals_playbook_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX deals_playbook_id ON public.deals USING btree (playbook_id);


--
-- Name: discovered_models_provider_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX discovered_models_provider_idx ON public.discovered_models USING btree (provider);


--
-- Name: emails_external_id_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX emails_external_id_unique ON public.emails USING btree (external_id) WHERE (external_id IS NOT NULL);


--
-- Name: idx_account_relationships_lookup; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_account_relationships_lookup ON public.account_relationships USING btree (org_id, relationship, status);


--
-- Name: idx_account_team_members_contact; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_account_team_members_contact ON public.account_team_members USING btree (contact_id, org_id);


--
-- Name: idx_account_team_members_team; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_account_team_members_team ON public.account_team_members USING btree (account_team_id);


--
-- Name: idx_account_teams_account; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_account_teams_account ON public.account_teams USING btree (account_id, org_id, is_active);


--
-- Name: idx_account_teams_dimension; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_account_teams_dimension ON public.account_teams USING btree (org_id, dimension);


--
-- Name: idx_accounts_account_type; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_accounts_account_type ON public.accounts USING btree (org_id, account_type) WHERE (((account_type)::text <> 'none'::text) AND (deleted_at IS NULL));


--
-- Name: idx_accounts_client_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_accounts_client_id ON public.accounts USING btree (client_id) WHERE (client_id IS NOT NULL);


--
-- Name: idx_accounts_external_refs; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_accounts_external_refs ON public.accounts USING gin (external_refs);


--
-- Name: idx_accounts_linkedin_company_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_accounts_linkedin_company_id ON public.accounts USING btree (org_id, linkedin_company_id) WHERE ((linkedin_company_id IS NOT NULL) AND (deleted_at IS NULL));


--
-- Name: idx_accounts_needs_domain_review; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_accounts_needs_domain_review ON public.accounts USING btree (org_id) WHERE (needs_domain_review = true);


--
-- Name: idx_accounts_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_accounts_org ON public.accounts USING btree (org_id);


--
-- Name: idx_accounts_research_meta_provider; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_accounts_research_meta_provider ON public.accounts USING gin (research_meta);


--
-- Name: idx_accounts_research_updated_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_accounts_research_updated_at ON public.accounts USING btree (research_updated_at) WHERE (research_updated_at IS NOT NULL);


--
-- Name: idx_accounts_revisit_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_accounts_revisit_date ON public.accounts USING btree (org_id, account_revisit_date) WHERE (account_revisit_date IS NOT NULL);


--
-- Name: idx_accounts_sla_tier; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_accounts_sla_tier ON public.accounts USING btree (sla_tier_id) WHERE (sla_tier_id IS NOT NULL);


--
-- Name: idx_acct_hierarchy_child; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_acct_hierarchy_child ON public.account_hierarchy USING btree (org_id, child_account_id);


--
-- Name: idx_acct_hierarchy_parent; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_acct_hierarchy_parent ON public.account_hierarchy USING btree (org_id, parent_account_id);


--
-- Name: idx_action_config_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_action_config_org ON public.action_config USING btree (org_id);


--
-- Name: idx_action_config_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_action_config_user ON public.action_config USING btree (user_id);


--
-- Name: idx_action_suggestions_action; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_action_suggestions_action ON public.action_suggestions USING btree (action_id);


--
-- Name: idx_action_suggestions_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_action_suggestions_org ON public.action_suggestions USING btree (org_id);


--
-- Name: idx_action_suggestions_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_action_suggestions_status ON public.action_suggestions USING btree (action_id, status);


--
-- Name: idx_action_suggestions_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_action_suggestions_user ON public.action_suggestions USING btree (user_id, status);


--
-- Name: idx_actions_case_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_case_id ON public.actions USING btree (case_id) WHERE (case_id IS NOT NULL);


--
-- Name: idx_actions_completed; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_completed ON public.actions USING btree (completed);


--
-- Name: idx_actions_contract_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_contract_id ON public.actions USING btree (contract_id) WHERE (contract_id IS NOT NULL);


--
-- Name: idx_actions_deal; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_deal ON public.actions USING btree (deal_id);


--
-- Name: idx_actions_deal_open; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_deal_open ON public.actions USING btree (deal_id) WHERE ((deal_id IS NOT NULL) AND ((status)::text <> 'completed'::text));


--
-- Name: idx_actions_deal_stage; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_deal_stage ON public.actions USING btree (deal_id, deal_stage);


--
-- Name: idx_actions_due_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_due_date ON public.actions USING btree (due_date);


--
-- Name: idx_actions_due_date_open; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_due_date_open ON public.actions USING btree (due_date, org_id) WHERE ((status)::text <> 'completed'::text);


--
-- Name: idx_actions_escalation; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_escalation ON public.actions USING btree (org_id, user_id, status, due_date) WHERE (((status)::text = 'pending'::text) AND (due_date IS NOT NULL));


--
-- Name: idx_actions_external_refs; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_external_refs ON public.actions USING gin (external_refs);


--
-- Name: idx_actions_handover; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_handover ON public.actions USING btree (handover_id, status) WHERE (handover_id IS NOT NULL);


--
-- Name: idx_actions_keywords; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_keywords ON public.actions USING gin (keywords);


--
-- Name: idx_actions_notification; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_notification ON public.actions USING btree (org_id, user_id, status, due_date) WHERE (((status)::text = 'pending'::text) AND (due_date IS NOT NULL));


--
-- Name: idx_actions_open; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_open ON public.actions USING btree (deal_id, completed) WHERE (completed = false);


--
-- Name: idx_actions_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_org ON public.actions USING btree (org_id);


--
-- Name: idx_actions_org_deal; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_org_deal ON public.actions USING btree (org_id, deal_id);


--
-- Name: idx_actions_org_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_org_status ON public.actions USING btree (org_id, status);


--
-- Name: idx_actions_org_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_org_user ON public.actions USING btree (org_id, user_id);


--
-- Name: idx_actions_org_user_open; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_org_user_open ON public.actions USING btree (org_id, user_id, status) WHERE ((status)::text <> 'completed'::text);


--
-- Name: idx_actions_org_user_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_org_user_status ON public.actions USING btree (org_id, user_id, status);


--
-- Name: idx_actions_playbook_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_playbook_id ON public.actions USING btree (playbook_id) WHERE (playbook_id IS NOT NULL);


--
-- Name: idx_actions_playbook_play; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_playbook_play ON public.actions USING btree (playbook_play_id) WHERE (playbook_play_id IS NOT NULL);


--
-- Name: idx_actions_snoozed_until; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_snoozed_until ON public.actions USING btree (snoozed_until) WHERE (snoozed_until IS NOT NULL);


--
-- Name: idx_actions_source; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_source ON public.actions USING btree (source);


--
-- Name: idx_actions_source_module; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_source_module ON public.actions USING btree (org_id, source_module) WHERE (source_module IS NOT NULL);


--
-- Name: idx_actions_source_rule; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_source_rule ON public.actions USING btree (deal_id, user_id, source_rule) WHERE ((completed = false) AND (source_rule IS NOT NULL));


--
-- Name: idx_actions_strap_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_strap_id ON public.actions USING btree (strap_id) WHERE (strap_id IS NOT NULL);


--
-- Name: idx_actions_type; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_type ON public.actions USING btree (action_type);


--
-- Name: idx_actions_unfilled_role; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_unfilled_role ON public.actions USING btree (org_id, intended_role_id) WHERE (assignment_source = 'project_owner'::text);


--
-- Name: idx_actions_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_user ON public.actions USING btree (user_id);


--
-- Name: idx_actions_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_actions_user_id ON public.actions USING btree (user_id);


--
-- Name: idx_agent_proposals_created; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_agent_proposals_created ON public.agent_proposals USING btree (created_at DESC);


--
-- Name: idx_agent_proposals_deal; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_agent_proposals_deal ON public.agent_proposals USING btree (deal_id) WHERE (deal_id IS NOT NULL);


--
-- Name: idx_agent_proposals_expires; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_agent_proposals_expires ON public.agent_proposals USING btree (expires_at) WHERE (expires_at IS NOT NULL);


--
-- Name: idx_agent_proposals_org_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_agent_proposals_org_status ON public.agent_proposals USING btree (org_id, status);


--
-- Name: idx_agent_proposals_org_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_agent_proposals_org_user ON public.agent_proposals USING btree (org_id, user_id);


--
-- Name: idx_agent_proposals_user_pending; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_agent_proposals_user_pending ON public.agent_proposals USING btree (user_id, status) WHERE ((status)::text = 'pending'::text);


--
-- Name: idx_ai_kill_switch_log_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ai_kill_switch_log_org ON public.ai_kill_switch_log USING btree (org_id, changed_at DESC);


--
-- Name: idx_ai_log_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ai_log_created_at ON public.ai_processing_log USING btree (created_at);


--
-- Name: idx_ai_log_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ai_log_user_id ON public.ai_processing_log USING btree (user_id);


--
-- Name: idx_ai_processing_log_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ai_processing_log_org ON public.ai_processing_log USING btree (org_id);


--
-- Name: idx_ai_token_usage_call_type; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ai_token_usage_call_type ON public.ai_token_usage USING btree (call_type);


--
-- Name: idx_ai_token_usage_org_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ai_token_usage_org_date ON public.ai_token_usage USING btree (org_id, created_at DESC);


--
-- Name: idx_ai_token_usage_org_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ai_token_usage_org_user ON public.ai_token_usage USING btree (org_id, user_id);


--
-- Name: idx_ai_token_usage_user_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ai_token_usage_user_date ON public.ai_token_usage USING btree (user_id, created_at DESC);


--
-- Name: idx_aie_org_created; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_aie_org_created ON public.activity_inflow_events USING btree (org_id, created_at DESC);


--
-- Name: idx_aie_org_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_aie_org_status ON public.activity_inflow_events USING btree (org_id, status) WHERE (status = 'pending_review'::text);


--
-- Name: idx_baseline_reports_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_baseline_reports_org ON public.baseline_reports USING btree (org_id, generated_at DESC);


--
-- Name: idx_baseline_reports_snapshot; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_baseline_reports_snapshot ON public.baseline_reports USING btree (snapshot_id, generated_at DESC);


--
-- Name: idx_baseline_snapshots_connection; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_baseline_snapshots_connection ON public.baseline_snapshots USING btree (connection_id, captured_at DESC);


--
-- Name: idx_baseline_snapshots_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_baseline_snapshots_org ON public.baseline_snapshots USING btree (org_id, captured_at DESC);


--
-- Name: idx_boq_items_boq; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_boq_items_boq ON public.boq_items USING btree (boq_id, sort_order);


--
-- Name: idx_boq_items_proc_ref; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_boq_items_proc_ref ON public.boq_items USING btree (boq_id, procurement_ref) WHERE (procurement_ref IS NOT NULL);


--
-- Name: idx_boq_items_proc_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_boq_items_proc_status ON public.boq_items USING btree (boq_id, procurement_status);


--
-- Name: idx_boq_items_vendor; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_boq_items_vendor ON public.boq_items USING btree (vendor_account_id) WHERE (vendor_account_id IS NOT NULL);


--
-- Name: idx_boq_progress_item; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_boq_progress_item ON public.boq_progress USING btree (boq_item_id, entry_date);


--
-- Name: idx_boq_progress_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_boq_progress_org ON public.boq_progress USING btree (org_id, entry_date);


--
-- Name: idx_boq_variations_boq; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_boq_variations_boq ON public.boq_variations USING btree (boq_id, status);


--
-- Name: idx_boqs_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_boqs_org ON public.boqs USING btree (org_id, handover_id);


--
-- Name: idx_cacfg_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cacfg_org ON public.contract_approval_config USING btree (org_id);


--
-- Name: idx_calendar_sync_history_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_calendar_sync_history_org ON public.calendar_sync_history USING btree (org_id);


--
-- Name: idx_calendar_sync_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_calendar_sync_status ON public.calendar_sync_history USING btree (status);


--
-- Name: idx_calendar_sync_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_calendar_sync_user ON public.calendar_sync_history USING btree (user_id);


--
-- Name: idx_calls_account; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_calls_account ON public.calls USING btree (account_id, occurred_at DESC) WHERE (account_id IS NOT NULL);


--
-- Name: idx_calls_callback_due; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_calls_callback_due ON public.calls USING btree (org_id, callback_requested_at) WHERE (callback_requested_at IS NOT NULL);


--
-- Name: idx_calls_client_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_calls_client_id ON public.calls USING btree (client_id, occurred_at DESC) WHERE (client_id IS NOT NULL);


--
-- Name: idx_calls_contact; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_calls_contact ON public.calls USING btree (contact_id, occurred_at DESC) WHERE (contact_id IS NOT NULL);


--
-- Name: idx_calls_deal; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_calls_deal ON public.calls USING btree (deal_id, occurred_at DESC) WHERE (deal_id IS NOT NULL);


--
-- Name: idx_calls_org_outcome; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_calls_org_outcome ON public.calls USING btree (org_id, outcome);


--
-- Name: idx_calls_prospect; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_calls_prospect ON public.calls USING btree (prospect_id, occurred_at DESC) WHERE (prospect_id IS NOT NULL);


--
-- Name: idx_calls_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_calls_status ON public.calls USING btree (org_id, status) WHERE ((status)::text <> ALL ((ARRAY['logged'::character varying, 'completed'::character varying])::text[]));


--
-- Name: idx_calls_step_log; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_calls_step_log ON public.calls USING btree (sequence_step_log_id) WHERE (sequence_step_log_id IS NOT NULL);


--
-- Name: idx_calls_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_calls_user ON public.calls USING btree (user_id, occurred_at DESC);


--
-- Name: idx_campaigns_client_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_campaigns_client_id ON public.prospecting_campaigns USING btree (client_id) WHERE (client_id IS NOT NULL);


--
-- Name: idx_campaigns_with_config_override; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_campaigns_with_config_override ON public.prospecting_campaigns USING btree (((prospecting_config_override IS NOT NULL))) WHERE (prospecting_config_override IS NOT NULL);


--
-- Name: idx_campaigns_with_schedule_override; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_campaigns_with_schedule_override ON public.prospecting_campaigns USING btree ((((daily_activation_cap IS NOT NULL) OR (send_window_start_hour IS NOT NULL)))) WHERE ((daily_activation_cap IS NOT NULL) OR (send_window_start_hour IS NOT NULL));


--
-- Name: idx_cappr_approver; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cappr_approver ON public.contract_approvals USING btree (approver_user_id) WHERE ((status)::text = 'pending'::text);


--
-- Name: idx_cappr_contract; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cappr_contract ON public.contract_approvals USING btree (contract_id);


--
-- Name: idx_case_history_case; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_case_history_case ON public.case_status_history USING btree (case_id);


--
-- Name: idx_case_history_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_case_history_org ON public.case_status_history USING btree (org_id);


--
-- Name: idx_case_notes_author; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_case_notes_author ON public.case_notes USING btree (author_id);


--
-- Name: idx_case_notes_case; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_case_notes_case ON public.case_notes USING btree (case_id);


--
-- Name: idx_case_notes_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_case_notes_org ON public.case_notes USING btree (org_id);


--
-- Name: idx_case_plays_action; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_case_plays_action ON public.case_plays USING btree (action_id) WHERE (action_id IS NOT NULL);


--
-- Name: idx_case_plays_case; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_case_plays_case ON public.case_plays USING btree (case_id);


--
-- Name: idx_case_plays_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_case_plays_org ON public.case_plays USING btree (org_id);


--
-- Name: idx_case_plays_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_case_plays_user ON public.case_plays USING btree (assigned_to);


--
-- Name: idx_cases_account; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cases_account ON public.cases USING btree (account_id);


--
-- Name: idx_cases_assigned_to; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cases_assigned_to ON public.cases USING btree (assigned_to);


--
-- Name: idx_cases_client_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cases_client_id ON public.cases USING btree (client_id) WHERE (client_id IS NOT NULL);


--
-- Name: idx_cases_contact; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cases_contact ON public.cases USING btree (contact_id);


--
-- Name: idx_cases_created_by; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cases_created_by ON public.cases USING btree (created_by);


--
-- Name: idx_cases_deal; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cases_deal ON public.cases USING btree (deal_id);


--
-- Name: idx_cases_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cases_org ON public.cases USING btree (org_id);


--
-- Name: idx_cases_sla; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cases_sla ON public.cases USING btree (org_id, response_due_at, resolution_due_at);


--
-- Name: idx_cases_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cases_status ON public.cases USING btree (org_id, status);


--
-- Name: idx_cases_team; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cases_team ON public.cases USING btree (assigned_team_id);


--
-- Name: idx_cdl_contact; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cdl_contact ON public.contact_dotted_lines USING btree (contact_id);


--
-- Name: idx_cdl_manager; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cdl_manager ON public.contact_dotted_lines USING btree (dotted_manager_id);


--
-- Name: idx_cdl_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cdl_org ON public.contact_dotted_lines USING btree (org_id);


--
-- Name: idx_cdv_contract; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cdv_contract ON public.contract_document_versions USING btree (contract_id);


--
-- Name: idx_cdv_current; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cdv_current ON public.contract_document_versions USING btree (contract_id, is_current);


--
-- Name: idx_cev_contract; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cev_contract ON public.contract_events USING btree (contract_id, created_at DESC);


--
-- Name: idx_cfd_org_campaign; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cfd_org_campaign ON public.custom_field_defs USING btree (org_id, campaign_id);


--
-- Name: idx_client_activities_client_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_client_activities_client_id ON public.client_activities USING btree (client_id);


--
-- Name: idx_client_activities_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_client_activities_created_at ON public.client_activities USING btree (client_id, created_at DESC);


--
-- Name: idx_client_team_client_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_client_team_client_id ON public.client_team_members USING btree (client_id);


--
-- Name: idx_client_team_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_client_team_user_id ON public.client_team_members USING btree (user_id);


--
-- Name: idx_clients_account_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_clients_account_id ON public.clients USING btree (account_id);


--
-- Name: idx_clients_org_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_clients_org_id ON public.clients USING btree (org_id);


--
-- Name: idx_clients_report_token; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_clients_report_token ON public.clients USING btree (report_token) WHERE (report_token IS NOT NULL);


--
-- Name: idx_comm_stewards_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_comm_stewards_org ON public.communication_stewards USING btree (org_id) WHERE (revoked_at IS NULL);


--
-- Name: idx_competitors_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_competitors_org ON public.competitors USING btree (org_id);


--
-- Name: idx_competitors_org_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_competitors_org_id ON public.competitors USING btree (org_id);


--
-- Name: idx_competitors_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_competitors_user ON public.competitors USING btree (user_id);


--
-- Name: idx_connection_job_events_connection; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_connection_job_events_connection ON public.connection_job_events USING btree (org_id, connection_id);


--
-- Name: idx_connection_job_events_from_account; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_connection_job_events_from_account ON public.connection_job_events USING btree (org_id, from_account_id) WHERE (from_account_id IS NOT NULL);


--
-- Name: idx_connection_job_events_owner_time; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_connection_job_events_owner_time ON public.connection_job_events USING btree (org_id, owner_id, detected_at DESC);


--
-- Name: idx_connection_job_events_to_account; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_connection_job_events_to_account ON public.connection_job_events USING btree (org_id, to_account_id) WHERE (to_account_id IS NOT NULL);


--
-- Name: idx_connection_snapshot_rows_connection; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_connection_snapshot_rows_connection ON public.connection_snapshot_rows USING btree (org_id, connection_id) WHERE (connection_id IS NOT NULL);


--
-- Name: idx_connection_snapshot_rows_snapshot; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_connection_snapshot_rows_snapshot ON public.connection_snapshot_rows USING btree (snapshot_id);


--
-- Name: idx_connection_snapshots_owner_time; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_connection_snapshots_owner_time ON public.connection_snapshots USING btree (org_id, owner_id, imported_at DESC);


--
-- Name: idx_contact_activities_contact; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contact_activities_contact ON public.contact_activities USING btree (contact_id);


--
-- Name: idx_contact_activities_created; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contact_activities_created ON public.contact_activities USING btree (created_at);


--
-- Name: idx_contact_identities_contact; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contact_identities_contact ON public.contact_identities USING btree (canonical_contact_id) WHERE (canonical_contact_id IS NOT NULL);


--
-- Name: idx_contact_identities_lookup; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contact_identities_lookup ON public.contact_identities USING btree (org_id, identity_type, identity_value);


--
-- Name: idx_contact_identities_pending; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contact_identities_pending ON public.contact_identities USING btree (org_id, status) WHERE ((status)::text = 'pending_review'::text);


--
-- Name: idx_contact_identities_prospect; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contact_identities_prospect ON public.contact_identities USING btree (canonical_prospect_id) WHERE (canonical_prospect_id IS NOT NULL);


--
-- Name: idx_contact_roles_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contact_roles_active ON public.contact_roles USING btree (org_id, side, sort_order) WHERE is_active;


--
-- Name: idx_contacts_account; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contacts_account ON public.contacts USING btree (account_id);


--
-- Name: idx_contacts_email; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contacts_email ON public.contacts USING btree (email);


--
-- Name: idx_contacts_email_snoozed; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contacts_email_snoozed ON public.contacts USING btree (org_id, email_snoozed) WHERE (email_snoozed = true);


--
-- Name: idx_contacts_external_refs; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contacts_external_refs ON public.contacts USING gin (external_refs);


--
-- Name: idx_contacts_last_contact; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contacts_last_contact ON public.contacts USING btree (last_contact_date);


--
-- Name: idx_contacts_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contacts_org ON public.contacts USING btree (org_id);


--
-- Name: idx_contacts_org_account; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contacts_org_account ON public.contacts USING btree (org_id, account_id);


--
-- Name: idx_contacts_org_email; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contacts_org_email ON public.contacts USING btree (org_id, email);


--
-- Name: idx_contacts_reports_to; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contacts_reports_to ON public.contacts USING btree (reports_to_contact_id) WHERE (reports_to_contact_id IS NOT NULL);


--
-- Name: idx_contacts_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contacts_user_id ON public.contacts USING btree (user_id);


--
-- Name: idx_contract_plays_contract; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contract_plays_contract ON public.contract_plays USING btree (contract_id);


--
-- Name: idx_contract_plays_org_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contract_plays_org_status ON public.contract_plays USING btree (org_id, status);


--
-- Name: idx_contract_plays_play; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contract_plays_play ON public.contract_plays USING btree (play_id);


--
-- Name: idx_contract_templates_org_type; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contract_templates_org_type ON public.contract_templates USING btree (org_id, contract_type) WHERE (is_active = true);


--
-- Name: idx_contracts_assignee; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contracts_assignee ON public.contracts USING btree (legal_assignee_id) WHERE (legal_assignee_id IS NOT NULL);


--
-- Name: idx_contracts_deal; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contracts_deal ON public.contracts USING btree (deal_id);


--
-- Name: idx_contracts_esign_request_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contracts_esign_request_id ON public.contracts USING btree (esign_request_id) WHERE (esign_request_id IS NOT NULL);


--
-- Name: idx_contracts_expiry; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contracts_expiry ON public.contracts USING btree (expiry_date) WHERE ((status)::text = 'active'::text);


--
-- Name: idx_contracts_in_review_sub_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contracts_in_review_sub_status ON public.contracts USING btree (org_id, review_sub_status) WHERE ((status)::text = 'in_review'::text);


--
-- Name: idx_contracts_legal_q; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contracts_legal_q ON public.contracts USING btree (org_id, legal_queue) WHERE ((status)::text = 'in_legal_review'::text);


--
-- Name: idx_contracts_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contracts_org ON public.contracts USING btree (org_id);


--
-- Name: idx_contracts_owner; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contracts_owner ON public.contracts USING btree (owner_id);


--
-- Name: idx_contracts_parent; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contracts_parent ON public.contracts USING btree (parent_contract_id) WHERE (parent_contract_id IS NOT NULL);


--
-- Name: idx_contracts_playbook; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contracts_playbook ON public.contracts USING btree (playbook_id) WHERE (playbook_id IS NOT NULL);


--
-- Name: idx_contracts_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contracts_status ON public.contracts USING btree (status);


--
-- Name: idx_conv_bindings_account; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_conv_bindings_account ON public.conversation_bindings USING btree (org_id, bound_account_id) WHERE (bound_account_id IS NOT NULL);


--
-- Name: idx_conv_bindings_handover; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_conv_bindings_handover ON public.conversation_bindings USING btree (org_id, handover_id) WHERE (handover_id IS NOT NULL);


--
-- Name: idx_conv_candidates_binding; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_conv_candidates_binding ON public.conversation_project_candidates USING btree (org_id, binding_id);


--
-- Name: idx_conv_candidates_handover; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_conv_candidates_handover ON public.conversation_project_candidates USING btree (org_id, handover_id);


--
-- Name: idx_cpi_action; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cpi_action ON public.contract_play_instances USING btree (action_id) WHERE (action_id IS NOT NULL);


--
-- Name: idx_cpi_contract; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cpi_contract ON public.contract_play_instances USING btree (contract_id, stage_key);


--
-- Name: idx_cpi_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cpi_org ON public.contract_play_instances USING btree (org_id);


--
-- Name: idx_cpi_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cpi_status ON public.contract_play_instances USING btree (contract_id, status);


--
-- Name: idx_crm_connections_client; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_crm_connections_client ON public.crm_connections USING btree (client_id) WHERE (client_id IS NOT NULL);


--
-- Name: idx_crm_connections_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_crm_connections_org ON public.crm_connections USING btree (org_id);


--
-- Name: idx_crm_schema_snapshots_connection; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_crm_schema_snapshots_connection ON public.crm_schema_snapshots USING btree (connection_id, captured_at DESC);


--
-- Name: idx_csig_contract; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_csig_contract ON public.contract_signatories USING btree (contract_id);


--
-- Name: idx_daily_work_entries_backfilled; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_daily_work_entries_backfilled ON public.daily_work_entries USING btree (org_id, user_id, entry_date) WHERE ((written_on IS NOT NULL) AND (written_on > entry_date));


--
-- Name: idx_deal_activities_created; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deal_activities_created ON public.deal_activities USING btree (created_at);


--
-- Name: idx_deal_activities_deal; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deal_activities_deal ON public.deal_activities USING btree (deal_id);


--
-- Name: idx_deal_health_config_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deal_health_config_org ON public.deal_health_config USING btree (org_id);


--
-- Name: idx_deal_health_config_org_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deal_health_config_org_id ON public.deal_health_config USING btree (org_id);


--
-- Name: idx_deal_plays_action; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deal_plays_action ON public.deal_play_instances USING btree (action_id) WHERE (action_id IS NOT NULL);


--
-- Name: idx_deal_plays_deal; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deal_plays_deal ON public.deal_play_instances USING btree (deal_id, stage_key);


--
-- Name: idx_deal_plays_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deal_plays_org ON public.deal_play_instances USING btree (org_id);


--
-- Name: idx_deal_plays_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deal_plays_status ON public.deal_play_instances USING btree (deal_id, status);


--
-- Name: idx_deal_plays_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_deal_plays_unique ON public.deal_play_instances USING btree (deal_id, play_id) WHERE (play_id IS NOT NULL);


--
-- Name: idx_deal_products_deal; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deal_products_deal ON public.deal_products USING btree (deal_id);


--
-- Name: idx_deal_products_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deal_products_org ON public.deal_products USING btree (org_id);


--
-- Name: idx_deal_products_prod; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deal_products_prod ON public.deal_products USING btree (product_id);


--
-- Name: idx_deal_stage_history_crm_deal; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deal_stage_history_crm_deal ON public.deal_stage_history USING btree (org_id, crm_deal_id, changed_at) WHERE (crm_deal_id IS NOT NULL);


--
-- Name: idx_deal_stage_history_deal; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deal_stage_history_deal ON public.deal_stage_history USING btree (org_id, deal_id, changed_at);


--
-- Name: idx_deal_team_deal; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deal_team_deal ON public.deal_team_members USING btree (deal_id);


--
-- Name: idx_deal_team_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deal_team_org ON public.deal_team_members USING btree (org_id);


--
-- Name: idx_deal_team_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deal_team_user ON public.deal_team_members USING btree (user_id);


--
-- Name: idx_deals_account; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deals_account ON public.deals USING btree (account_id);


--
-- Name: idx_deals_close_push; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deals_close_push ON public.deals USING btree (close_date_push_count);


--
-- Name: idx_deals_expected_close; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deals_expected_close ON public.deals USING btree (expected_close_date);


--
-- Name: idx_deals_external_refs; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deals_external_refs ON public.deals USING gin (external_refs);


--
-- Name: idx_deals_handover_playbook; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deals_handover_playbook ON public.deals USING btree (handover_playbook_id) WHERE (handover_playbook_id IS NOT NULL);


--
-- Name: idx_deals_health_score; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deals_health_score ON public.deals USING btree (health_score);


--
-- Name: idx_deals_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deals_org ON public.deals USING btree (org_id);


--
-- Name: idx_deals_org_owner; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deals_org_owner ON public.deals USING btree (org_id, owner_id);


--
-- Name: idx_deals_org_stage; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deals_org_stage ON public.deals USING btree (org_id, stage);


--
-- Name: idx_deals_owner; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deals_owner ON public.deals USING btree (owner_id);


--
-- Name: idx_deals_stage; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deals_stage ON public.deals USING btree (stage);


--
-- Name: idx_deals_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_deals_user_id ON public.deals USING btree (user_id);


--
-- Name: idx_dpi_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dpi_active ON public.deal_play_instances USING btree (handover_id, status) WHERE ((handover_id IS NOT NULL) AND (status <> 'cancelled'::text));


--
-- Name: idx_dpi_go_live_anchored; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dpi_go_live_anchored ON public.deal_play_instances USING btree (deal_id) WHERE (((due_anchor)::text = 'go_live'::text) AND (status <> ALL (ARRAY['completed'::text, 'skipped'::text])));


--
-- Name: idx_dpi_handover; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dpi_handover ON public.deal_play_instances USING btree (handover_id, stage_key) WHERE (handover_id IS NOT NULL);


--
-- Name: idx_dpi_owner_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dpi_owner_user ON public.deal_play_instances USING btree (owner_user_id) WHERE (owner_user_id IS NOT NULL);


--
-- Name: idx_dpi_playbook_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dpi_playbook_id ON public.deal_play_instances USING btree (playbook_id) WHERE (playbook_id IS NOT NULL);


--
-- Name: idx_dwe_user_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dwe_user_date ON public.daily_work_exceptions USING btree (org_id, user_id, exception_date);


--
-- Name: idx_dwen_account_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dwen_account_date ON public.daily_work_entries USING btree (org_id, account_id, entry_date DESC) WHERE (account_id IS NOT NULL);


--
-- Name: idx_dwen_activity_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dwen_activity_date ON public.daily_work_entries USING btree (org_id, activity_type_key, entry_date);


--
-- Name: idx_dwen_item_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dwen_item_date ON public.daily_work_entries USING btree (item_id, entry_date DESC);


--
-- Name: idx_dwen_user_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dwen_user_date ON public.daily_work_entries USING btree (org_id, user_id, entry_date DESC);


--
-- Name: idx_dwi_account; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dwi_account ON public.daily_work_items USING btree (org_id, account_id) WHERE (account_id IS NOT NULL);


--
-- Name: idx_dwi_activity; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dwi_activity ON public.daily_work_items USING btree (org_id, activity_type_key);


--
-- Name: idx_dwi_anchor; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dwi_anchor ON public.daily_work_items USING btree (org_id, anchor_kind, anchor_id) WHERE (anchor_kind IS NOT NULL);


--
-- Name: idx_dwi_owner_open; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dwi_owner_open ON public.daily_work_items USING btree (org_id, owner_user_id, status);


--
-- Name: idx_dwi_play_instance; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dwi_play_instance ON public.daily_work_items USING btree (play_instance_id) WHERE (play_instance_id IS NOT NULL);


--
-- Name: idx_dwi_target; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dwi_target ON public.daily_work_items USING btree (org_id, target_date) WHERE ((target_date IS NOT NULL) AND (status = ANY (ARRAY['yet_to_start'::text, 'in_progress'::text, 'in_review'::text])));


--
-- Name: idx_dwma_pending_by_project; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dwma_pending_by_project ON public.daily_work_move_approvals USING btree (org_id, handover_id) WHERE (decision = 'pending'::text);


--
-- Name: idx_dwma_request; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dwma_request ON public.daily_work_move_approvals USING btree (request_id, batch_id);


--
-- Name: idx_dwmb_pending; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dwmb_pending ON public.daily_work_move_batches USING btree (request_id) WHERE (status = 'pending'::text);


--
-- Name: idx_dwme_request_batch; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dwme_request_batch ON public.daily_work_move_entries USING btree (request_id, batch_id);


--
-- Name: idx_dwme_target_open; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dwme_target_open ON public.daily_work_move_entries USING btree (target_entry_id) WHERE (needs_edit OR (outcome = 'left_out_too_long'::text));


--
-- Name: idx_dwmr_owner; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dwmr_owner ON public.daily_work_move_requests USING btree (org_id, owner_user_id, created_at DESC);


--
-- Name: idx_dwmr_recurring_pending; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dwmr_recurring_pending ON public.daily_work_move_requests USING btree (org_id, owner_user_id) WHERE (recurring_decision = 'pending'::text);


--
-- Name: idx_dwmr_target_open; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dwmr_target_open ON public.daily_work_move_requests USING btree (org_id, target_handover_id) WHERE is_open;


--
-- Name: idx_dws_user_effective; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dws_user_effective ON public.daily_work_schedules USING btree (org_id, user_id, effective_from DESC);


--
-- Name: idx_ecf_date_value; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ecf_date_value ON public.entity_custom_fields USING btree (org_id, entity_type, field_key, value_date) WHERE (value_date IS NOT NULL);


--
-- Name: idx_ecf_number_value; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ecf_number_value ON public.entity_custom_fields USING btree (org_id, entity_type, field_key, value_number) WHERE (value_number IS NOT NULL);


--
-- Name: idx_ecf_org_entity; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ecf_org_entity ON public.entity_custom_fields USING btree (org_id, entity_type, entity_id);


--
-- Name: idx_ecf_org_entity_campaign; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ecf_org_entity_campaign ON public.entity_custom_fields USING btree (org_id, entity_type, entity_id, campaign_id);


--
-- Name: idx_ecf_org_type_key; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ecf_org_type_key ON public.entity_custom_fields USING btree (org_id, entity_type, field_key);


--
-- Name: idx_ede_org_detected; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ede_org_detected ON public.email_delivery_events USING btree (org_id, detected_at);


--
-- Name: idx_ede_prospect; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ede_prospect ON public.email_delivery_events USING btree (prospect_id) WHERE (prospect_id IS NOT NULL);


--
-- Name: idx_eee_org_time; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_eee_org_time ON public.email_engagement_events USING btree (org_id, occurred_at);


--
-- Name: idx_eee_step_log; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_eee_step_log ON public.email_engagement_events USING btree (step_log_id);


--
-- Name: idx_email_filter_log_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_email_filter_log_org ON public.email_filter_log USING btree (org_id, sync_date DESC);


--
-- Name: idx_email_filter_log_reason; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_email_filter_log_reason ON public.email_filter_log USING btree (org_id, reason, sync_date DESC);


--
-- Name: idx_email_filter_log_sync_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_email_filter_log_sync_date ON public.email_filter_log USING btree (sync_date);


--
-- Name: idx_email_sync_history_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_email_sync_history_org ON public.email_sync_history USING btree (org_id);


--
-- Name: idx_email_sync_history_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_email_sync_history_user ON public.email_sync_history USING btree (user_id, created_at DESC);


--
-- Name: idx_email_threads_handover; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_email_threads_handover ON public.email_threads USING btree (handover_id);


--
-- Name: idx_emails_contact; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_emails_contact ON public.emails USING btree (contact_id);


--
-- Name: idx_emails_conversation; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_emails_conversation ON public.emails USING btree (org_id, conversation_id) WHERE (conversation_id IS NOT NULL);


--
-- Name: idx_emails_conversation_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_emails_conversation_id ON public.emails USING btree (conversation_id) WHERE (conversation_id IS NOT NULL);


--
-- Name: idx_emails_conversation_quotable; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_emails_conversation_quotable ON public.emails USING btree (conversation_id, sent_at DESC) WHERE (((direction)::text = 'sent'::text) AND (body_quotable IS NOT NULL));


--
-- Name: idx_emails_deal; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_emails_deal ON public.emails USING btree (deal_id);


--
-- Name: idx_emails_deal_conversation; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_emails_deal_conversation ON public.emails USING btree (org_id, user_id, deal_id, conversation_id) WHERE ((deal_id IS NOT NULL) AND (conversation_id IS NOT NULL));


--
-- Name: idx_emails_external_data; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_emails_external_data ON public.emails USING gin (external_data);


--
-- Name: idx_emails_external_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_emails_external_id ON public.emails USING btree (user_id, external_id);


--
-- Name: idx_emails_handover; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_emails_handover ON public.emails USING btree (handover_id) WHERE (handover_id IS NOT NULL);


--
-- Name: idx_emails_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_emails_org ON public.emails USING btree (org_id);


--
-- Name: idx_emails_org_deal; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_emails_org_deal ON public.emails USING btree (org_id, deal_id);


--
-- Name: idx_emails_prospect; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_emails_prospect ON public.emails USING btree (prospect_id) WHERE (prospect_id IS NOT NULL);


--
-- Name: idx_emails_prospect_inbox; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_emails_prospect_inbox ON public.emails USING btree (org_id, sent_at DESC) WHERE (prospect_id IS NOT NULL);


--
-- Name: idx_emails_provider; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_emails_provider ON public.emails USING btree (provider);


--
-- Name: idx_emails_sender_account; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_emails_sender_account ON public.emails USING btree (sender_account_id) WHERE (sender_account_id IS NOT NULL);


--
-- Name: idx_emails_sent_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_emails_sent_at ON public.emails USING btree (sent_at);


--
-- Name: idx_emails_untagged; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_emails_untagged ON public.emails USING btree (org_id, contact_id) WHERE ((deal_id IS NULL) AND (contact_id IS NOT NULL));


--
-- Name: idx_emails_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_emails_user_id ON public.emails USING btree (user_id);


--
-- Name: idx_enrichment_credit_log_account; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_enrichment_credit_log_account ON public.enrichment_credit_log USING btree (account_id) WHERE (account_id IS NOT NULL);


--
-- Name: idx_enrichment_credit_log_org_provider_time; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_enrichment_credit_log_org_provider_time ON public.enrichment_credit_log USING btree (org_id, provider, occurred_at DESC);


--
-- Name: idx_enrichment_credit_log_org_time; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_enrichment_credit_log_org_time ON public.enrichment_credit_log USING btree (org_id, occurred_at DESC);


--
-- Name: idx_enrichment_credit_log_prospect; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_enrichment_credit_log_prospect ON public.enrichment_credit_log USING btree (prospect_id) WHERE (prospect_id IS NOT NULL);


--
-- Name: idx_enrichment_credit_log_provider_time; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_enrichment_credit_log_provider_time ON public.enrichment_credit_log USING btree (provider, occurred_at DESC);


--
-- Name: idx_entity_signals_org_entity; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_entity_signals_org_entity ON public.entity_signals USING btree (org_id, entity_type, entity_id);


--
-- Name: idx_entity_signals_org_key_observed; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_entity_signals_org_key_observed ON public.entity_signals USING btree (org_id, key, observed_at);


--
-- Name: idx_etl_row_log_batch; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_etl_row_log_batch ON public.etl_row_log USING btree (batch);


--
-- Name: idx_handover_commitments_handover; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_handover_commitments_handover ON public.sales_handover_commitments USING btree (handover_id, commitment_type);


--
-- Name: idx_handover_plays_handover; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_handover_plays_handover ON public.sales_handover_plays USING btree (handover_id);


--
-- Name: idx_handover_plays_instance; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_handover_plays_instance ON public.sales_handover_plays USING btree (play_instance_id);


--
-- Name: idx_hcd_calendar_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_hcd_calendar_date ON public.holiday_calendar_dates USING btree (calendar_id, holiday_date);


--
-- Name: idx_li_msg_events_inbound; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_li_msg_events_inbound ON public.linkedin_message_events USING btree (org_id, prospect_id, occurred_at) WHERE (direction = 'inbound'::text);


--
-- Name: idx_li_msg_events_prospect; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_li_msg_events_prospect ON public.linkedin_message_events USING btree (org_id, prospect_id, occurred_at DESC);


--
-- Name: idx_li_msg_events_urn; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_li_msg_events_urn ON public.linkedin_message_events USING btree (org_id, message_urn);


--
-- Name: idx_linkedin_connections_company_domain; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_linkedin_connections_company_domain ON public.linkedin_connections USING btree (org_id, lower(company_domain)) WHERE (company_domain IS NOT NULL);


--
-- Name: idx_linkedin_connections_member_urn; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_linkedin_connections_member_urn ON public.linkedin_connections USING btree (org_id, member_urn) WHERE (member_urn IS NOT NULL);


--
-- Name: idx_linkedin_connections_owner; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_linkedin_connections_owner ON public.linkedin_connections USING btree (org_id, owner_id);


--
-- Name: idx_linkedin_connections_slug; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_linkedin_connections_slug ON public.linkedin_connections USING btree (org_id, lower("substring"(linkedin_url, '/in/([^/?#]+)'::text))) WHERE (linkedin_url IS NOT NULL);


--
-- Name: idx_linkedin_profiles_activity_gin; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_linkedin_profiles_activity_gin ON public.linkedin_profiles USING gin (activity);


--
-- Name: idx_linkedin_profiles_experience_gin; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_linkedin_profiles_experience_gin ON public.linkedin_profiles USING gin (experience);


--
-- Name: idx_linkedin_profiles_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_linkedin_profiles_org ON public.linkedin_profiles USING btree (org_id) WHERE (deleted_at IS NULL);


--
-- Name: idx_linkedin_profiles_slug; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_linkedin_profiles_slug ON public.linkedin_profiles USING btree (org_id, linkedin_slug) WHERE (deleted_at IS NULL);


--
-- Name: idx_list_signal_mappings_org_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_list_signal_mappings_org_active ON public.list_signal_mappings USING btree (org_id, active);


--
-- Name: idx_ma_meeting_contact; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_ma_meeting_contact ON public.meeting_attendees USING btree (meeting_id, contact_id) WHERE (contact_id IS NOT NULL);


--
-- Name: idx_ma_meeting_prospect; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_ma_meeting_prospect ON public.meeting_attendees USING btree (meeting_id, prospect_id) WHERE (prospect_id IS NOT NULL);


--
-- Name: idx_meeting_attendees_meeting_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_meeting_attendees_meeting_org ON public.meeting_attendees USING btree (meeting_id, org_id);


--
-- Name: idx_meeting_attendees_org_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_meeting_attendees_org_id ON public.meeting_attendees USING btree (org_id);


--
-- Name: idx_meeting_attendees_prospect_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_meeting_attendees_prospect_id ON public.meeting_attendees USING btree (prospect_id) WHERE (prospect_id IS NOT NULL);


--
-- Name: idx_meeting_transcripts_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_meeting_transcripts_org ON public.meeting_transcripts USING btree (org_id);


--
-- Name: idx_meetings_account_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_meetings_account_id ON public.meetings USING btree (account_id) WHERE (account_id IS NOT NULL);


--
-- Name: idx_meetings_action_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_meetings_action_id ON public.meetings USING btree (action_id) WHERE (action_id IS NOT NULL);


--
-- Name: idx_meetings_external_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_meetings_external_id ON public.meetings USING btree (external_id);


--
-- Name: idx_meetings_handover_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_meetings_handover_id ON public.meetings USING btree (handover_id) WHERE (handover_id IS NOT NULL);


--
-- Name: idx_meetings_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_meetings_org ON public.meetings USING btree (org_id);


--
-- Name: idx_meetings_prospect_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_meetings_prospect_id ON public.meetings USING btree (prospect_id) WHERE (prospect_id IS NOT NULL);


--
-- Name: idx_meetings_source; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_meetings_source ON public.meetings USING btree (source);


--
-- Name: idx_meetings_start_time; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_meetings_start_time ON public.meetings USING btree (start_time);


--
-- Name: idx_meetings_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_meetings_user ON public.meetings USING btree (user_id);


--
-- Name: idx_module_req_org_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_module_req_org_status ON public.module_access_requests USING btree (org_id, status);


--
-- Name: idx_msteams_attachments_message; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_msteams_attachments_message ON public.msteams_message_attachments USING btree (message_id);


--
-- Name: idx_msteams_connections_entra; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_msteams_connections_entra ON public.msteams_connections USING btree (org_id, entra_object_id) WHERE (entra_object_id IS NOT NULL);


--
-- Name: idx_msteams_connections_stale; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_msteams_connections_stale ON public.msteams_connections USING btree (org_id, last_discovery_at) WHERE ((status = 'connected'::text) AND (capture_enabled = true));


--
-- Name: idx_msteams_conversations_graph_lookup; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_msteams_conversations_graph_lookup ON public.msteams_conversations USING btree (org_id, graph_id);


--
-- Name: idx_msteams_conversations_readable; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_msteams_conversations_readable ON public.msteams_conversations USING btree (org_id, connection_id, is_readable) WHERE (kind = 'channel'::text);


--
-- Name: idx_msteams_conversations_triage; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_msteams_conversations_triage ON public.msteams_conversations USING btree (org_id, binding_status, last_activity_at DESC);


--
-- Name: idx_msteams_conversations_watched; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_msteams_conversations_watched ON public.msteams_conversations USING btree (org_id, is_watched) WHERE (is_watched = true);


--
-- Name: idx_msteams_messages_conversation; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_msteams_messages_conversation ON public.msteams_messages USING btree (conversation_id, sent_at DESC);


--
-- Name: idx_msteams_messages_handover; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_msteams_messages_handover ON public.msteams_messages USING btree (org_id, handover_id, sent_at DESC) WHERE ((handover_id IS NOT NULL) AND (excluded_at IS NULL) AND (deleted_at IS NULL) AND (is_system_event = false));


--
-- Name: idx_msteams_messages_sender; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_msteams_messages_sender ON public.msteams_messages USING btree (org_id, from_entra_id);


--
-- Name: idx_msteams_messages_thread; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_msteams_messages_thread ON public.msteams_messages USING btree (thread_id, sent_at DESC);


--
-- Name: idx_msteams_messages_unassigned; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_msteams_messages_unassigned ON public.msteams_messages USING btree (org_id, sent_at DESC) WHERE ((handover_id IS NULL) AND (excluded_at IS NULL) AND (deleted_at IS NULL) AND (is_system_event = false));


--
-- Name: idx_msteams_participants_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_msteams_participants_user ON public.msteams_conversation_participants USING btree (org_id, user_id) WHERE (user_id IS NOT NULL);


--
-- Name: idx_msteams_subscriptions_owner; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_msteams_subscriptions_owner ON public.msteams_subscriptions USING btree (owner_connection_id) WHERE (status = ANY (ARRAY['active'::text, 'expiring'::text]));


--
-- Name: idx_msteams_subscriptions_renewal; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_msteams_subscriptions_renewal ON public.msteams_subscriptions USING btree (expires_at) WHERE (status = ANY (ARRAY['active'::text, 'expiring'::text]));


--
-- Name: idx_msteams_threads_handover; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_msteams_threads_handover ON public.msteams_threads USING btree (org_id, handover_id) WHERE (handover_id IS NOT NULL);


--
-- Name: idx_msteams_threads_unassigned; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_msteams_threads_unassigned ON public.msteams_threads USING btree (org_id, last_message_at DESC) WHERE (handover_id IS NULL);


--
-- Name: idx_notif_deliveries_notification; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_notif_deliveries_notification ON public.notification_deliveries USING btree (notification_id);


--
-- Name: idx_notif_deliveries_org_created; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_notif_deliveries_org_created ON public.notification_deliveries USING btree (org_id, created_at DESC);


--
-- Name: idx_notif_deliveries_user_created; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_notif_deliveries_user_created ON public.notification_deliveries USING btree (user_id, created_at DESC);


--
-- Name: idx_notif_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_notif_org ON public.notifications USING btree (org_id);


--
-- Name: idx_notif_user_all; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_notif_user_all ON public.notifications USING btree (user_id, created_at DESC);


--
-- Name: idx_notif_user_unread; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_notif_user_unread ON public.notifications USING btree (user_id, created_at DESC) WHERE (read_at IS NULL);


--
-- Name: idx_oauth_tokens_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_oauth_tokens_org ON public.oauth_tokens USING btree (org_id);


--
-- Name: idx_oauth_tokens_org_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_oauth_tokens_org_user ON public.oauth_tokens USING btree (org_id, user_id);


--
-- Name: idx_oauth_tokens_user_provider; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_oauth_tokens_user_provider ON public.oauth_tokens USING btree (user_id, provider);


--
-- Name: idx_org_action_config_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_org_action_config_org ON public.org_action_config USING btree (org_id);


--
-- Name: idx_org_credentials_lookup; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_org_credentials_lookup ON public.org_credentials USING btree (org_id, purpose, provider) WHERE (status = 'active'::text);


--
-- Name: idx_org_functions_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_org_functions_org ON public.org_functions USING btree (org_id);


--
-- Name: idx_org_hierarchy_one_solid; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_org_hierarchy_one_solid ON public.org_hierarchy USING btree (org_id, user_id) WHERE ((relationship_type)::text = 'solid'::text);


--
-- Name: idx_org_hierarchy_org_reports_to; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_org_hierarchy_org_reports_to ON public.org_hierarchy USING btree (org_id, reports_to);


--
-- Name: idx_org_hierarchy_org_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_org_hierarchy_org_user ON public.org_hierarchy USING btree (org_id, user_id);


--
-- Name: idx_org_hierarchy_relationship_type; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_org_hierarchy_relationship_type ON public.org_hierarchy USING btree (org_id, relationship_type);


--
-- Name: idx_org_hierarchy_reports_to; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_org_hierarchy_reports_to ON public.org_hierarchy USING btree (reports_to);


--
-- Name: idx_org_integrations_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_org_integrations_org ON public.org_integrations USING btree (org_id);


--
-- Name: idx_org_integrations_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_org_integrations_status ON public.org_integrations USING btree (org_id, status);


--
-- Name: idx_org_integrations_sync_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_org_integrations_sync_status ON public.org_integrations USING btree (integration_type, sync_status);


--
-- Name: idx_org_invitations_email; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_org_invitations_email ON public.org_invitations USING btree (email);


--
-- Name: idx_org_invitations_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_org_invitations_org ON public.org_invitations USING btree (org_id);


--
-- Name: idx_org_invitations_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_org_invitations_status ON public.org_invitations USING btree (org_id, status);


--
-- Name: idx_org_invitations_token; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_org_invitations_token ON public.org_invitations USING btree (token);


--
-- Name: idx_org_roles_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_org_roles_org ON public.org_roles USING btree (org_id) WHERE (is_active = true);


--
-- Name: idx_org_skill_installs_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_org_skill_installs_org ON public.org_skill_installs USING btree (org_id);


--
-- Name: idx_org_status_labels_lookup; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_org_status_labels_lookup ON public.org_status_labels USING btree (org_id, entity_class);


--
-- Name: idx_org_storage_accounts_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_org_storage_accounts_active ON public.org_storage_accounts USING btree (org_id, provider) WHERE is_active;


--
-- Name: idx_org_twilio_accounts_subaccount_sid; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_org_twilio_accounts_subaccount_sid ON public.org_twilio_accounts USING btree (subaccount_sid);


--
-- Name: idx_org_users_org_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_org_users_org_id ON public.org_users USING btree (org_id);


--
-- Name: idx_org_users_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_org_users_user_id ON public.org_users USING btree (user_id);


--
-- Name: idx_organizations_slug; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_organizations_slug ON public.organizations USING btree (slug);


--
-- Name: idx_organizations_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_organizations_status ON public.organizations USING btree (status);


--
-- Name: idx_pactions_due; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_pactions_due ON public.prospecting_actions USING btree (due_date) WHERE ((status)::text = 'pending'::text);


--
-- Name: idx_pactions_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_pactions_org ON public.prospecting_actions USING btree (org_id);


--
-- Name: idx_pactions_playbook; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_pactions_playbook ON public.prospecting_actions USING btree (playbook_id) WHERE (playbook_id IS NOT NULL);


--
-- Name: idx_pactions_prospect; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_pactions_prospect ON public.prospecting_actions USING btree (prospect_id);


--
-- Name: idx_pactions_scheduled; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_pactions_scheduled ON public.prospecting_actions USING btree (scheduled_at) WHERE ((status)::text = 'pending'::text);


--
-- Name: idx_pactions_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_pactions_status ON public.prospecting_actions USING btree (org_id, user_id, status);


--
-- Name: idx_pactions_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_pactions_user ON public.prospecting_actions USING btree (org_id, user_id);


--
-- Name: idx_pactivities_prospect; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_pactivities_prospect ON public.prospecting_activities USING btree (prospect_id);


--
-- Name: idx_pddr_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_pddr_org ON public.play_due_date_revisions USING btree (org_id, revised_at);


--
-- Name: idx_pddr_project; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_pddr_project ON public.play_due_date_revisions USING btree (project_play_instance_id, revised_at) WHERE (project_play_instance_id IS NOT NULL);


--
-- Name: idx_pe_grants_lookup; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_pe_grants_lookup ON public.prospecting_edit_grants USING btree (org_id, owner_id, manager_id);


--
-- Name: idx_pi_org_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_pi_org_status ON public.prospecting_insights USING btree (org_id, status, last_seen_at DESC);


--
-- Name: idx_pipeline_stages_org_pipeline; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_pipeline_stages_org_pipeline ON public.pipeline_stages USING btree (org_id, pipeline);


--
-- Name: idx_play_assignees_instance; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_play_assignees_instance ON public.deal_play_assignees USING btree (instance_id);


--
-- Name: idx_play_assignees_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_play_assignees_user ON public.deal_play_assignees USING btree (user_id);


--
-- Name: idx_play_evidence_daily_entry; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_play_evidence_daily_entry ON public.play_evidence USING btree (daily_work_entry_id) WHERE (daily_work_entry_id IS NOT NULL);


--
-- Name: idx_play_evidence_instance; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_play_evidence_instance ON public.play_evidence USING btree (project_play_instance_id) WHERE (revoked_at IS NULL);


--
-- Name: idx_play_evidence_msteams; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_play_evidence_msteams ON public.play_evidence USING btree (msteams_message_id) WHERE (msteams_message_id IS NOT NULL);


--
-- Name: idx_play_evidence_storage_file; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_play_evidence_storage_file ON public.play_evidence USING btree (storage_file_id) WHERE (storage_file_id IS NOT NULL);


--
-- Name: idx_play_note_attachments_note; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_play_note_attachments_note ON public.play_note_attachments USING btree (play_note_id, created_at);


--
-- Name: idx_play_note_attachments_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_play_note_attachments_org ON public.play_note_attachments USING btree (org_id);


--
-- Name: idx_play_notes_author; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_play_notes_author ON public.play_notes USING btree (author_id);


--
-- Name: idx_play_notes_daily_entry; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_play_notes_daily_entry ON public.play_notes USING btree (daily_work_entry_id) WHERE (daily_work_entry_id IS NOT NULL);


--
-- Name: idx_play_notes_instance; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_play_notes_instance ON public.play_notes USING btree (project_play_instance_id, created_at DESC) WHERE (deleted_at IS NULL);


--
-- Name: idx_play_notes_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_play_notes_org ON public.play_notes USING btree (org_id);


--
-- Name: idx_play_roles_play; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_play_roles_play ON public.playbook_play_roles USING btree (play_id);


--
-- Name: idx_play_roles_role; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_play_roles_role ON public.playbook_play_roles USING btree (role_id);


--
-- Name: idx_playbook_plays_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_playbook_plays_org ON public.playbook_plays USING btree (org_id);


--
-- Name: idx_playbook_plays_playbook; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_playbook_plays_playbook ON public.playbook_plays USING btree (playbook_id, stage_key, sort_order);


--
-- Name: idx_playbook_plays_version; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_playbook_plays_version ON public.playbook_plays USING btree (playbook_id, version_number);


--
-- Name: idx_playbook_registrations_org_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_playbook_registrations_org_id ON public.playbook_registrations USING btree (org_id);


--
-- Name: idx_playbook_registrations_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_playbook_registrations_status ON public.playbook_registrations USING btree (status);


--
-- Name: idx_playbook_registrations_submitter; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_playbook_registrations_submitter ON public.playbook_registrations USING btree (submitter_id);


--
-- Name: idx_playbook_roles_playbook; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_playbook_roles_playbook ON public.playbook_roles USING btree (playbook_id);


--
-- Name: idx_playbook_roles_role; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_playbook_roles_role ON public.playbook_roles USING btree (role_id);


--
-- Name: idx_playbook_stages_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_playbook_stages_org ON public.playbook_stages USING btree (org_id);


--
-- Name: idx_playbook_stages_playbook; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_playbook_stages_playbook ON public.playbook_stages USING btree (playbook_id);


--
-- Name: idx_playbook_teams_team_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_playbook_teams_team_id ON public.playbook_teams USING btree (team_id);


--
-- Name: idx_playbook_user_access_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_playbook_user_access_user_id ON public.playbook_user_access USING btree (user_id);


--
-- Name: idx_playbook_versions_playbook_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_playbook_versions_playbook_id ON public.playbook_versions USING btree (playbook_id);


--
-- Name: idx_playbook_versions_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_playbook_versions_status ON public.playbook_versions USING btree (status);


--
-- Name: idx_playbooks_current_version; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_playbooks_current_version ON public.playbooks USING btree (current_version_id);


--
-- Name: idx_playbooks_is_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_playbooks_is_active ON public.playbooks USING btree (is_active);


--
-- Name: idx_pmd_org_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_pmd_org_date ON public.prospecting_metric_daily USING btree (org_id, metric_date);


--
-- Name: idx_portal_users_client_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_portal_users_client_id ON public.client_portal_users USING btree (client_id);


--
-- Name: idx_portal_users_invite_token; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_portal_users_invite_token ON public.client_portal_users USING btree (invite_token) WHERE (invite_token IS NOT NULL);


--
-- Name: idx_portal_users_magic_token; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_portal_users_magic_token ON public.client_portal_users USING btree (magic_token) WHERE (magic_token IS NOT NULL);


--
-- Name: idx_ppa_instance; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ppa_instance ON public.project_play_assignees USING btree (instance_id);


--
-- Name: idx_ppa_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ppa_user ON public.project_play_assignees USING btree (user_id);


--
-- Name: idx_ppd_contact; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ppd_contact ON public.pavan_preview_data USING btree (contact_id);


--
-- Name: idx_ppd_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ppd_user ON public.pavan_preview_data USING btree (mongo_user_id);


--
-- Name: idx_ppd_ws; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ppd_ws ON public.pavan_preview_data USING btree (workspace_id);


--
-- Name: idx_ppi_action; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ppi_action ON public.project_play_instances USING btree (action_id) WHERE (action_id IS NOT NULL);


--
-- Name: idx_ppi_baseline; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ppi_baseline ON public.project_play_instances USING btree (handover_id, baseline_due_date) WHERE (baseline_due_date IS NOT NULL);


--
-- Name: idx_ppi_depends_on; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ppi_depends_on ON public.project_play_instances USING gin (depends_on) WHERE (depends_on IS NOT NULL);


--
-- Name: idx_ppi_display_order; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ppi_display_order ON public.project_play_instances USING btree (handover_id, stage_key, sort_order);


--
-- Name: idx_ppi_go_live_anchored; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ppi_go_live_anchored ON public.project_play_instances USING btree (handover_id) WHERE (((due_anchor)::text = 'go_live'::text) AND (status <> ALL (ARRAY['completed'::text, 'skipped'::text])));


--
-- Name: idx_ppi_handover_stage; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ppi_handover_stage ON public.project_play_instances USING btree (handover_id, stage_key);


--
-- Name: idx_ppi_handover_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ppi_handover_status ON public.project_play_instances USING btree (handover_id, status);


--
-- Name: idx_ppi_in_review; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ppi_in_review ON public.project_play_instances USING btree (org_id, handover_id) WHERE (status = 'in_review'::text);


--
-- Name: idx_ppi_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ppi_org ON public.project_play_instances USING btree (org_id);


--
-- Name: idx_ppi_owner_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ppi_owner_user ON public.project_play_instances USING btree (owner_user_id) WHERE (owner_user_id IS NOT NULL);


--
-- Name: idx_ppi_parent; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ppi_parent ON public.project_play_instances USING btree (parent_instance_id) WHERE (parent_instance_id IS NOT NULL);


--
-- Name: idx_ppi_playbook_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ppi_playbook_id ON public.project_play_instances USING btree (playbook_id) WHERE (playbook_id IS NOT NULL);


--
-- Name: idx_ppi_project_start_anchored; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ppi_project_start_anchored ON public.project_play_instances USING btree (handover_id) WHERE (((due_anchor)::text = 'project_start'::text) AND (status <> ALL (ARRAY['completed'::text, 'skipped'::text])));


--
-- Name: idx_ppi_scope_added; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ppi_scope_added ON public.project_play_instances USING btree (handover_id) WHERE (scope_added_at IS NOT NULL);


--
-- Name: idx_ppi_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_ppi_unique ON public.project_play_instances USING btree (handover_id, play_id) WHERE (play_id IS NOT NULL);


--
-- Name: idx_ppst_handover; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ppst_handover ON public.project_play_status_transitions USING btree (org_id, handover_id, created_at DESC);


--
-- Name: idx_ppst_instance; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ppst_instance ON public.project_play_status_transitions USING btree (project_play_instance_id, created_at DESC);


--
-- Name: idx_ppw_handover; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ppw_handover ON public.project_play_watchers USING btree (org_id, handover_id);


--
-- Name: idx_ppw_play_instance; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ppw_play_instance ON public.project_play_watchers USING btree (play_instance_id) WHERE (play_instance_id IS NOT NULL);


--
-- Name: idx_ppw_play_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_ppw_play_unique ON public.project_play_watchers USING btree (handover_id, user_id, play_instance_id) WHERE (play_instance_id IS NOT NULL);


--
-- Name: idx_ppw_project_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_ppw_project_unique ON public.project_play_watchers USING btree (handover_id, user_id) WHERE (play_instance_id IS NULL);


--
-- Name: idx_product_catalog_group; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_product_catalog_group ON public.product_catalog USING btree (group_id);


--
-- Name: idx_product_catalog_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_product_catalog_org ON public.product_catalog USING btree (org_id);


--
-- Name: idx_product_catalog_sku; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_product_catalog_sku ON public.product_catalog USING btree (org_id, sku) WHERE ((sku IS NOT NULL) AND ((sku)::text <> ''::text));


--
-- Name: idx_product_catalog_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_product_catalog_status ON public.product_catalog USING btree (org_id, status);


--
-- Name: idx_product_groups_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_product_groups_org ON public.product_groups USING btree (org_id);


--
-- Name: idx_product_groups_parent; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_product_groups_parent ON public.product_groups USING btree (parent_id);


--
-- Name: idx_project_contacts_contact; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_project_contacts_contact ON public.project_contacts USING btree (org_id, contact_id);


--
-- Name: idx_project_contacts_ctx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_project_contacts_ctx ON public.project_contacts USING btree (context_type, context_id);


--
-- Name: idx_project_contacts_side; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_project_contacts_side ON public.project_contacts USING btree (context_type, context_id, side);


--
-- Name: idx_project_folders_handover; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_project_folders_handover ON public.project_folders USING btree (handover_id);


--
-- Name: idx_project_members_approved; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_project_members_approved ON public.project_members USING btree (context_type, context_id, user_id) WHERE (status = 'approved'::text);


--
-- Name: idx_project_members_can_manage; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_project_members_can_manage ON public.project_members USING btree (context_type, context_id, user_id) WHERE ((can_manage = true) AND (status = 'approved'::text));


--
-- Name: idx_project_members_ctx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_project_members_ctx ON public.project_members USING btree (context_type, context_id, status);


--
-- Name: idx_project_members_side; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_project_members_side ON public.project_members USING btree (context_type, context_id, side) WHERE (status = 'approved'::text);


--
-- Name: idx_project_members_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_project_members_user ON public.project_members USING btree (org_id, user_id);


--
-- Name: idx_project_stages_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_project_stages_org ON public.project_stages USING btree (org_id, handover_id);


--
-- Name: idx_project_tab_viewers_lookup; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_project_tab_viewers_lookup ON public.project_tab_viewers USING btree (handover_id, tab_key);


--
-- Name: idx_prompts_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prompts_org ON public.prompts USING btree (org_id);


--
-- Name: idx_proposals_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_proposals_org ON public.proposals USING btree (org_id);


--
-- Name: idx_prospect_notes_prospect; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospect_notes_prospect ON public.prospect_notes USING btree (org_id, prospect_id, created_at DESC);


--
-- Name: idx_prospect_phones_org_prospect; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospect_phones_org_prospect ON public.prospect_phones USING btree (org_id, prospect_id);


--
-- Name: idx_prospecting_actions_escalation_scan; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospecting_actions_escalation_scan ON public.prospecting_actions USING btree (org_id, due_date, escalation_tier) WHERE (((status)::text = 'pending'::text) AND (escalation_tier < 3));


--
-- Name: idx_prospecting_actions_immediate_scan; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospecting_actions_immediate_scan ON public.prospecting_actions USING btree (org_id, due_date) WHERE (((status)::text = 'pending'::text) AND (notification_sent_at IS NULL));


--
-- Name: idx_prospecting_actions_strap_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospecting_actions_strap_id ON public.prospecting_actions USING btree (strap_id) WHERE (strap_id IS NOT NULL);


--
-- Name: idx_prospecting_activities_org_created; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospecting_activities_org_created ON public.prospecting_activities USING btree (org_id, created_at DESC);


--
-- Name: idx_prospecting_activities_org_prospect_type; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospecting_activities_org_prospect_type ON public.prospecting_activities USING btree (org_id, prospect_id, activity_type);


--
-- Name: idx_prospecting_campaigns_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospecting_campaigns_org ON public.prospecting_campaigns USING btree (org_id);


--
-- Name: idx_prospecting_campaigns_org_owner; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospecting_campaigns_org_owner ON public.prospecting_campaigns USING btree (org_id, owner_id);


--
-- Name: idx_prospecting_campaigns_org_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospecting_campaigns_org_status ON public.prospecting_campaigns USING btree (org_id, status);


--
-- Name: idx_prospecting_campaigns_owner; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospecting_campaigns_owner ON public.prospecting_campaigns USING btree (owner_id);


--
-- Name: idx_prospects_account; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospects_account ON public.prospects USING btree (account_id) WHERE (account_id IS NOT NULL);


--
-- Name: idx_prospects_campaign; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospects_campaign ON public.prospects USING btree (campaign_id) WHERE (campaign_id IS NOT NULL);


--
-- Name: idx_prospects_client_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospects_client_id ON public.prospects USING btree (client_id) WHERE (client_id IS NOT NULL);


--
-- Name: idx_prospects_company_domain; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospects_company_domain ON public.prospects USING btree (org_id, company_domain);


--
-- Name: idx_prospects_contact; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospects_contact ON public.prospects USING btree (contact_id) WHERE (contact_id IS NOT NULL);


--
-- Name: idx_prospects_created_by; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospects_created_by ON public.prospects USING btree (org_id, created_by);


--
-- Name: idx_prospects_deleted; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospects_deleted ON public.prospects USING btree (org_id, deleted_at);


--
-- Name: idx_prospects_email; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospects_email ON public.prospects USING btree (org_id, email);


--
-- Name: idx_prospects_external_refs; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospects_external_refs ON public.prospects USING gin (external_refs);


--
-- Name: idx_prospects_linkedin_activity; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospects_linkedin_activity ON public.prospects USING gin (linkedin_activity);


--
-- Name: idx_prospects_linkedin_slug; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospects_linkedin_slug ON public.prospects USING btree (org_id, lower("substring"((linkedin_url)::text, '/in/([^/?#]+)'::text))) WHERE ((linkedin_url IS NOT NULL) AND (deleted_at IS NULL));


--
-- Name: idx_prospects_member_urn; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospects_member_urn ON public.prospects USING btree (org_id, member_urn) WHERE ((member_urn IS NOT NULL) AND (deleted_at IS NULL));


--
-- Name: idx_prospects_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospects_org ON public.prospects USING btree (org_id);


--
-- Name: idx_prospects_org_campaign_stage; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospects_org_campaign_stage ON public.prospects USING btree (org_id, campaign_id, stage) WHERE (deleted_at IS NULL);


--
-- Name: idx_prospects_owner; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospects_owner ON public.prospects USING btree (org_id, owner_id);


--
-- Name: idx_prospects_research_due; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospects_research_due ON public.prospects USING btree (research_next_attempt_at) WHERE (((research_status)::text = 'queued'::text) AND (deleted_at IS NULL));


--
-- Name: idx_prospects_research_meta_provider; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospects_research_meta_provider ON public.prospects USING gin (research_meta);


--
-- Name: idx_prospects_research_owner; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospects_research_owner ON public.prospects USING btree (org_id, owner_id, research_status) WHERE ((research_status IS NOT NULL) AND (deleted_at IS NULL));


--
-- Name: idx_prospects_revisit_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospects_revisit_date ON public.prospects USING btree (org_id, stage, revisit_date) WHERE (revisit_date IS NOT NULL);


--
-- Name: idx_prospects_sales_profile_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospects_sales_profile_id ON public.prospects USING btree (org_id, sales_profile_id) WHERE ((sales_profile_id IS NOT NULL) AND (deleted_at IS NULL));


--
-- Name: idx_prospects_stage; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prospects_stage ON public.prospects USING btree (org_id, stage);


--
-- Name: idx_prt_expires_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prt_expires_at ON public.password_reset_tokens USING btree (expires_at);


--
-- Name: idx_prt_token_hash; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prt_token_hash ON public.password_reset_tokens USING btree (token_hash);


--
-- Name: idx_prt_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_prt_user_id ON public.password_reset_tokens USING btree (user_id);


--
-- Name: idx_psa_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_psa_active ON public.prospecting_sender_accounts USING btree (org_id, user_id) WHERE (is_active = true);


--
-- Name: idx_psa_client_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_psa_client_active ON public.prospecting_sender_accounts USING btree (org_id, client_id) WHERE (is_active = true);


--
-- Name: idx_psa_client_email_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_psa_client_email_unique ON public.prospecting_sender_accounts USING btree (client_id, email) WHERE (client_id IS NOT NULL);


--
-- Name: idx_psa_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_psa_org ON public.prospecting_sender_accounts USING btree (org_id);


--
-- Name: idx_psa_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_psa_user ON public.prospecting_sender_accounts USING btree (org_id, user_id);


--
-- Name: idx_psa_user_email_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_psa_user_email_unique ON public.prospecting_sender_accounts USING btree (user_id, email) WHERE (user_id IS NOT NULL);


--
-- Name: idx_push_subs_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_push_subs_org ON public.push_subscriptions USING btree (org_id);


--
-- Name: idx_push_subs_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_push_subs_user ON public.push_subscriptions USING btree (user_id);


--
-- Name: idx_rule_violations_entity; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_rule_violations_entity ON public.rule_violations USING btree (entity_type, entity_id) WHERE (resolved_at IS NULL);


--
-- Name: idx_rule_violations_rule; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_rule_violations_rule ON public.rule_violations USING btree (rule_id, detected_at DESC);


--
-- Name: idx_sa_audit_admin; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sa_audit_admin ON public.super_admin_audit_log USING btree (super_admin_id);


--
-- Name: idx_sa_audit_created; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sa_audit_created ON public.super_admin_audit_log USING btree (created_at DESC);


--
-- Name: idx_sa_audit_target; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sa_audit_target ON public.super_admin_audit_log USING btree (target_type, target_id);


--
-- Name: idx_sales_handovers_account; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sales_handovers_account ON public.sales_handovers USING btree (account_id, org_id);


--
-- Name: idx_sales_handovers_kind; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sales_handovers_kind ON public.sales_handovers USING btree (org_id, project_kind);


--
-- Name: idx_sales_handovers_org_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sales_handovers_org_status ON public.sales_handovers USING btree (org_id, status);


--
-- Name: idx_sales_handovers_playbook; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sales_handovers_playbook ON public.sales_handovers USING btree (org_id, playbook_id) WHERE (playbook_id IS NOT NULL);


--
-- Name: idx_sales_handovers_service_owner; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sales_handovers_service_owner ON public.sales_handovers USING btree (assigned_service_owner_id, status);


--
-- Name: idx_sales_handovers_standing; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sales_handovers_standing ON public.sales_handovers USING btree (org_id, retired_at, created_at DESC) WHERE (tracking_mode = 'standing'::text);


--
-- Name: idx_se_experiment; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_se_experiment ON public.sequence_enrollments USING btree (experiment_id) WHERE (experiment_id IS NOT NULL);


--
-- Name: idx_seq_enroll_current_step_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_seq_enroll_current_step_id ON public.sequence_enrollments USING btree (current_step_id);


--
-- Name: idx_seq_enroll_thread_paused; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_seq_enroll_thread_paused ON public.sequence_enrollments USING btree (org_id, enrolled_by) WHERE (((status)::text = 'paused'::text) AND ((stop_reason)::text = 'thread_sender_blocked'::text));


--
-- Name: idx_seq_enrollments_org_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_seq_enrollments_org_id ON public.sequence_enrollments USING btree (org_id);


--
-- Name: idx_seq_enrollments_prospect_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_seq_enrollments_prospect_id ON public.sequence_enrollments USING btree (prospect_id);


--
-- Name: idx_seq_enrollments_status_due; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_seq_enrollments_status_due ON public.sequence_enrollments USING btree (status, next_step_due) WHERE ((status)::text = 'active'::text);


--
-- Name: idx_seq_step_logs_draft_overdue; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_seq_step_logs_draft_overdue ON public.sequence_step_logs USING btree (scheduled_send_at) WHERE ((status)::text = 'draft'::text);


--
-- Name: idx_seq_step_logs_enrollment_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_seq_step_logs_enrollment_id ON public.sequence_step_logs USING btree (enrollment_id);


--
-- Name: idx_seq_step_logs_li_lease; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_seq_step_logs_li_lease ON public.sequence_step_logs USING btree (lease_expires_at) WHERE (((channel)::text = 'linkedin'::text) AND ((status)::text = 'sending'::text));


--
-- Name: idx_seq_step_logs_prospect_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_seq_step_logs_prospect_id ON public.sequence_step_logs USING btree (prospect_id);


--
-- Name: idx_seq_step_logs_scheduled; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_seq_step_logs_scheduled ON public.sequence_step_logs USING btree (scheduled_send_at) WHERE ((status)::text = 'scheduled'::text);


--
-- Name: idx_seq_step_logs_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_seq_step_logs_status ON public.sequence_step_logs USING btree (org_id, status) WHERE ((status)::text = 'draft'::text);


--
-- Name: idx_sequence_step_logs_health; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sequence_step_logs_health ON public.sequence_step_logs USING btree (org_id, status, fired_at DESC) WHERE ((status)::text = ANY ((ARRAY['failed'::character varying, 'draft'::character varying, 'sent'::character varying, 'completed'::character varying])::text[]));


--
-- Name: idx_sequence_steps_sequence_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sequence_steps_sequence_id ON public.sequence_steps USING btree (sequence_id);


--
-- Name: idx_sequences_client_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sequences_client_id ON public.sequences USING btree (client_id) WHERE (client_id IS NOT NULL);


--
-- Name: idx_sequences_org_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sequences_org_id ON public.sequences USING btree (org_id);


--
-- Name: idx_sexp_sequence; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sexp_sequence ON public.sequence_experiments USING btree (sequence_id, status);


--
-- Name: idx_sf_activity_log_dir; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sf_activity_log_dir ON public.sf_activity_log USING btree (org_id, direction);


--
-- Name: idx_sf_activity_log_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sf_activity_log_org ON public.sf_activity_log USING btree (org_id, processed_at DESC);


--
-- Name: idx_shc_handover_open_due; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_shc_handover_open_due ON public.sales_handover_commitments USING btree (handover_id, due_date) WHERE (((status)::text = ANY ((ARRAY['open'::character varying, 'in_progress'::character varying])::text[])) AND (due_date IS NOT NULL));


--
-- Name: idx_shc_org_open_due; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_shc_org_open_due ON public.sales_handover_commitments USING btree (org_id, due_date) WHERE ((status)::text = ANY ((ARRAY['open'::character varying, 'in_progress'::character varying])::text[]));


--
-- Name: idx_shce_commitment; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_shce_commitment ON public.sales_handover_commitment_events USING btree (commitment_id, created_at);


--
-- Name: idx_signal_defs_org_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_signal_defs_org_active ON public.signal_defs USING btree (org_id, active);


--
-- Name: idx_skill_bundles_name; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_skill_bundles_name ON public.skill_bundles USING btree (name, status, published_at DESC);


--
-- Name: idx_skill_prompt_versions_skill; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_skill_prompt_versions_skill ON public.skill_prompt_versions USING btree (skill_name, first_seen DESC);


--
-- Name: idx_skill_runs_bundle; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_skill_runs_bundle ON public.skill_runs USING btree (bundle_id) WHERE (bundle_id IS NOT NULL);


--
-- Name: idx_skill_runs_org_hook; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_skill_runs_org_hook ON public.skill_runs USING btree (org_id, skill_name, hook_category);


--
-- Name: idx_skill_runs_org_prospect; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_skill_runs_org_prospect ON public.skill_runs USING btree (org_id, prospect_id) WHERE (prospect_id IS NOT NULL);


--
-- Name: idx_skill_runs_org_skill_created; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_skill_runs_org_skill_created ON public.skill_runs USING btree (org_id, skill_name, created_at DESC);


--
-- Name: idx_sla_tiers_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sla_tiers_org ON public.sla_tiers USING btree (org_id) WHERE (is_active = true);


--
-- Name: idx_ssl_email_fired; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ssl_email_fired ON public.sequence_step_logs USING btree (prospect_id, fired_at) WHERE (((channel)::text = 'email'::text) AND ((status)::text = ANY ((ARRAY['sending'::character varying, 'sent'::character varying])::text[])));


--
-- Name: idx_ssl_li_connreq_released; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ssl_li_connreq_released ON public.sequence_step_logs USING btree (org_id, COALESCE(fired_at, scheduled_send_at)) WHERE (((channel)::text = 'linkedin'::text) AND (step_intent = 'connection_request'::text));


--
-- Name: idx_ssl_sender_fired; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ssl_sender_fired ON public.sequence_step_logs USING btree (sender_account_id, fired_at) WHERE (sender_account_id IS NOT NULL);


--
-- Name: idx_ssv_exp_step; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ssv_exp_step ON public.sequence_step_variants USING btree (experiment_id, sequence_step_id);


--
-- Name: idx_storage_files_contact_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_storage_files_contact_id ON public.storage_files USING btree (contact_id);


--
-- Name: idx_storage_files_deal_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_storage_files_deal_id ON public.storage_files USING btree (deal_id);


--
-- Name: idx_storage_files_folder; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_storage_files_folder ON public.storage_files USING btree (org_id, provider, folder_id) WHERE (folder_id IS NOT NULL);


--
-- Name: idx_storage_files_folder_path; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_storage_files_folder_path ON public.storage_files USING gin (folder_path);


--
-- Name: idx_storage_files_handover; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_storage_files_handover ON public.storage_files USING btree (handover_id) WHERE (handover_id IS NOT NULL);


--
-- Name: idx_storage_files_imported; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_storage_files_imported ON public.storage_files USING btree (imported_at DESC);


--
-- Name: idx_storage_files_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_storage_files_org ON public.storage_files USING btree (org_id);


--
-- Name: idx_storage_files_provider; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_storage_files_provider ON public.storage_files USING btree (provider, provider_file_id);


--
-- Name: idx_storage_files_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_storage_files_user_id ON public.storage_files USING btree (user_id);


--
-- Name: idx_strap_actions_action; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_strap_actions_action ON public.strap_actions USING btree (action_table, action_id);


--
-- Name: idx_strap_actions_strap; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_strap_actions_strap ON public.strap_actions USING btree (strap_id);


--
-- Name: idx_straps_active_entity; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_straps_active_entity ON public.straps USING btree (entity_type, entity_id) WHERE ((status)::text = 'active'::text);


--
-- Name: idx_straps_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_straps_created_at ON public.straps USING btree (created_at DESC);


--
-- Name: idx_straps_entity; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_straps_entity ON public.straps USING btree (entity_type, entity_id);


--
-- Name: idx_straps_org_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_straps_org_id ON public.straps USING btree (org_id);


--
-- Name: idx_straps_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_straps_status ON public.straps USING btree (status);


--
-- Name: idx_super_admins_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_super_admins_active ON public.super_admins USING btree (user_id) WHERE (revoked_at IS NULL);


--
-- Name: idx_super_admins_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_super_admins_user_id ON public.super_admins USING btree (user_id);


--
-- Name: idx_target_profiles_org_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_target_profiles_org_active ON public.target_profiles USING btree (org_id, active);


--
-- Name: idx_td_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_td_org ON public.tracking_domains USING btree (org_id, status);


--
-- Name: idx_team_dimensions_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_team_dimensions_org ON public.team_dimensions USING btree (org_id, is_active, sort_order);


--
-- Name: idx_team_memberships_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_team_memberships_org ON public.team_memberships USING btree (org_id);


--
-- Name: idx_team_memberships_team; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_team_memberships_team ON public.team_memberships USING btree (team_id);


--
-- Name: idx_team_memberships_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_team_memberships_user ON public.team_memberships USING btree (user_id);


--
-- Name: idx_team_memberships_user_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_team_memberships_user_org ON public.team_memberships USING btree (user_id, org_id);


--
-- Name: idx_teams_org_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_teams_org_active ON public.teams USING btree (org_id, is_active);


--
-- Name: idx_teams_org_dimension; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_teams_org_dimension ON public.teams USING btree (org_id, dimension);


--
-- Name: idx_teams_org_role_key; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_teams_org_role_key ON public.teams USING btree (org_id, org_role_key) WHERE ((is_active = true) AND (org_role_key IS NOT NULL));


--
-- Name: idx_teams_parent; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_teams_parent ON public.teams USING btree (parent_team_id);


--
-- Name: idx_transcripts_deal; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_transcripts_deal ON public.meeting_transcripts USING btree (deal_id);


--
-- Name: idx_transcripts_fulltext; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_transcripts_fulltext ON public.meeting_transcripts USING gin (to_tsvector('english'::regconfig, transcript_text));


--
-- Name: idx_transcripts_meeting; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_transcripts_meeting ON public.meeting_transcripts USING btree (meeting_id);


--
-- Name: idx_transcripts_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_transcripts_status ON public.meeting_transcripts USING btree (analysis_status);


--
-- Name: idx_transcripts_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_transcripts_user ON public.meeting_transcripts USING btree (user_id);


--
-- Name: idx_user_linkedin_seats_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_linkedin_seats_user ON public.user_linkedin_seats USING btree (org_id, user_id);


--
-- Name: idx_user_module_access; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_module_access ON public.user_module_access USING btree (org_id, user_id);


--
-- Name: idx_user_preferences_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_preferences_org ON public.user_preferences USING btree (org_id);


--
-- Name: idx_user_prompts_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_prompts_org ON public.user_prompts USING btree (org_id);


--
-- Name: idx_user_prompts_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_user_prompts_user ON public.user_prompts USING btree (user_id);


--
-- Name: idx_users_department; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_users_department ON public.users USING btree (department) WHERE (department IS NOT NULL);


--
-- Name: idx_users_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_users_org ON public.users USING btree (org_id);


--
-- Name: idx_users_twilio_did; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_users_twilio_did ON public.users USING btree (twilio_did) WHERE (twilio_did IS NOT NULL);


--
-- Name: idx_users_twilio_did_sid; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_users_twilio_did_sid ON public.users USING btree (twilio_did_sid) WHERE (twilio_did_sid IS NOT NULL);


--
-- Name: idx_value_history_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_value_history_date ON public.deal_value_history USING btree (changed_at);


--
-- Name: idx_value_history_deal; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_value_history_deal ON public.deal_value_history USING btree (deal_id);


--
-- Name: idx_wa_capture_requests_org; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_wa_capture_requests_org ON public.whatsapp_capture_requests USING btree (org_id, status, created_at DESC);


--
-- Name: idx_wa_costs_org_category; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_wa_costs_org_category ON public.whatsapp_message_costs USING btree (org_id, category);


--
-- Name: idx_wa_costs_org_time; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_wa_costs_org_time ON public.whatsapp_message_costs USING btree (org_id, created_at);


--
-- Name: idx_wa_group_members_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_wa_group_members_user ON public.whatsapp_session_group_members USING btree (org_id, user_id) WHERE (left_at IS NULL);


--
-- Name: idx_wa_messages_org_time; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_wa_messages_org_time ON public.whatsapp_messages USING btree (org_id, created_at DESC);


--
-- Name: idx_wa_messages_thread_manual; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_wa_messages_thread_manual ON public.whatsapp_messages USING btree (thread_id, handover_tagged_at DESC) WHERE (handover_source = 'manual'::text);


--
-- Name: idx_wa_messages_thread_outbound; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_wa_messages_thread_outbound ON public.whatsapp_messages USING btree (thread_id, sent_at DESC) WHERE ((direction = 'outbound'::text) AND (handover_id IS NOT NULL));


--
-- Name: idx_wa_messages_thread_time; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_wa_messages_thread_time ON public.whatsapp_messages USING btree (thread_id, created_at DESC);


--
-- Name: idx_wa_messages_unassigned; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_wa_messages_unassigned ON public.whatsapp_messages USING btree (org_id, created_at DESC) WHERE ((handover_id IS NULL) AND (excluded_at IS NULL));


--
-- Name: idx_wa_participants_phone; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_wa_participants_phone ON public.whatsapp_thread_participants USING btree (org_id, wa_phone);


--
-- Name: idx_wa_participants_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_wa_participants_user ON public.whatsapp_thread_participants USING btree (org_id, user_id) WHERE (user_id IS NOT NULL);


--
-- Name: idx_wa_session_groups_triage; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_wa_session_groups_triage ON public.whatsapp_session_groups USING btree (org_id, binding_status, last_message_at DESC);


--
-- Name: idx_wa_session_groups_watched; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_wa_session_groups_watched ON public.whatsapp_session_groups USING btree (session_id, group_jid) INCLUDE (is_watched, binding_status);


--
-- Name: idx_wa_template_grants_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_wa_template_grants_user ON public.whatsapp_template_grants USING btree (org_id, user_id);


--
-- Name: idx_wa_templates_org_review; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_wa_templates_org_review ON public.whatsapp_templates USING btree (org_id, review_status);


--
-- Name: idx_wa_templates_org_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_wa_templates_org_status ON public.whatsapp_templates USING btree (org_id, status);


--
-- Name: idx_wa_templates_purpose; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_wa_templates_purpose ON public.whatsapp_templates USING btree (org_id, purpose) WHERE (status = 'approved'::text);


--
-- Name: idx_wa_threads_handover; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_wa_threads_handover ON public.whatsapp_threads USING btree (handover_id) WHERE (handover_id IS NOT NULL);


--
-- Name: idx_wa_threads_session_unbound; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_wa_threads_session_unbound ON public.whatsapp_threads USING btree (org_id, updated_at DESC) WHERE ((source = 'session'::text) AND (handover_id IS NULL));


--
-- Name: idx_whatsapp_messages_handover; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_whatsapp_messages_handover ON public.whatsapp_messages USING btree (handover_id) WHERE (handover_id IS NOT NULL);


--
-- Name: idx_whatsapp_messages_media_pending; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_whatsapp_messages_media_pending ON public.whatsapp_messages USING btree (org_id, media_status) WHERE (media_status = ANY (ARRAY['pending'::text, 'failed'::text]));


--
-- Name: idx_whatsapp_messages_media_recoverable; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_whatsapp_messages_media_recoverable ON public.whatsapp_messages USING btree (media_expires_at) WHERE ((wa_media_id IS NOT NULL) AND (media_status = ANY (ARRAY['pending'::text, 'failed'::text])));


--
-- Name: idx_whatsapp_messages_media_removed; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_whatsapp_messages_media_removed ON public.whatsapp_messages USING btree (org_id, media_removed_at DESC) WHERE (media_removed_at IS NOT NULL);


--
-- Name: idx_whatsapp_messages_media_unreviewed; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_whatsapp_messages_media_unreviewed ON public.whatsapp_messages USING btree (org_id, media_status) WHERE ((media_status = 'stored'::text) AND (media_reviewed_at IS NULL));


--
-- Name: idx_whatsapp_messages_session_media_expiry; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_whatsapp_messages_session_media_expiry ON public.whatsapp_messages USING btree (media_expires_at) WHERE ((media_source = 'session'::text) AND (media_status = ANY (ARRAY['pending'::text, 'failed'::text])));


--
-- Name: idx_whatsapp_messages_session_media_pending; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_whatsapp_messages_session_media_pending ON public.whatsapp_messages USING btree (media_expires_at, id) WHERE ((media_source = 'session'::text) AND (media_status = ANY (ARRAY['pending'::text, 'failed'::text])));


--
-- Name: idx_workflow_branches_step; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_workflow_branches_step ON public.workflow_branches USING btree (step_id, sort_order);


--
-- Name: idx_workflow_executions_entity; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_workflow_executions_entity ON public.workflow_executions USING btree (entity_type, entity_id, started_at DESC);


--
-- Name: idx_workflow_executions_workflow; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_workflow_executions_workflow ON public.workflow_executions USING btree (workflow_id, started_at DESC);


--
-- Name: idx_workflow_rules_org_entity; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_workflow_rules_org_entity ON public.workflow_rules USING btree (org_id, entity, trigger) WHERE ((is_active = true) AND (step_id IS NULL));


--
-- Name: idx_workflow_rules_step; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_workflow_rules_step ON public.workflow_rules USING btree (step_id);


--
-- Name: idx_workflow_steps_workflow; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_workflow_steps_workflow ON public.workflow_steps USING btree (workflow_id, sort_order);


--
-- Name: idx_workflows_org_entity_trigger; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_workflows_org_entity_trigger ON public.workflows USING btree (org_id, entity, trigger) WHERE (is_active = true);


--
-- Name: org_credentials_active_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX org_credentials_active_unique ON public.org_credentials USING btree (org_id, purpose, COALESCE(user_id, 0), provider) WHERE (status = 'active'::text);


--
-- Name: org_integrations_org_type_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX org_integrations_org_type_unique ON public.org_integrations USING btree (org_id, integration_type);


--
-- Name: playbooks_org_default_clm; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX playbooks_org_default_clm ON public.playbooks USING btree (org_id) WHERE ((is_default = true) AND ((type)::text = 'clm'::text));


--
-- Name: playbooks_org_default_custom; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX playbooks_org_default_custom ON public.playbooks USING btree (org_id) WHERE ((is_default = true) AND ((type)::text = 'custom'::text));


--
-- Name: playbooks_org_default_handover_s2i; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX playbooks_org_default_handover_s2i ON public.playbooks USING btree (org_id) WHERE ((is_default = true) AND ((type)::text = 'handover_s2i'::text));


--
-- Name: playbooks_org_default_market; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX playbooks_org_default_market ON public.playbooks USING btree (org_id) WHERE ((is_default = true) AND ((type)::text = 'market'::text));


--
-- Name: playbooks_org_default_product; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX playbooks_org_default_product ON public.playbooks USING btree (org_id) WHERE ((is_default = true) AND ((type)::text = 'product'::text));


--
-- Name: playbooks_org_default_prospecting; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX playbooks_org_default_prospecting ON public.playbooks USING btree (org_id) WHERE ((is_default = true) AND ((type)::text = 'prospecting'::text));


--
-- Name: playbooks_org_default_sales; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX playbooks_org_default_sales ON public.playbooks USING btree (org_id) WHERE ((is_default = true) AND ((type)::text = 'sales'::text));


--
-- Name: playbooks_org_default_service; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX playbooks_org_default_service ON public.playbooks USING btree (org_id) WHERE ((is_default = true) AND ((type)::text = 'service'::text));


--
-- Name: playbooks_org_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX playbooks_org_id ON public.playbooks USING btree (org_id);


--
-- Name: prompts_org_default_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX prompts_org_default_unique ON public.prompts USING btree (org_id, key) WHERE (user_id IS NULL);


--
-- Name: prompts_user_override_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX prompts_user_override_unique ON public.prompts USING btree (org_id, user_id, key) WHERE (user_id IS NOT NULL);


--
-- Name: uq_action_config_user_org; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_action_config_user_org ON public.action_config USING btree (user_id, org_id);


--
-- Name: uq_actions_case_play; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_actions_case_play ON public.actions USING btree (case_id, playbook_play_id) WHERE ((case_id IS NOT NULL) AND (playbook_play_id IS NOT NULL));


--
-- Name: uq_actions_case_source_rule; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_actions_case_source_rule ON public.actions USING btree (case_id, source_rule) WHERE ((case_id IS NOT NULL) AND (source_rule IS NOT NULL));


--
-- Name: uq_actions_contract_play; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_actions_contract_play ON public.actions USING btree (contract_id, playbook_play_id) WHERE ((contract_id IS NOT NULL) AND (playbook_play_id IS NOT NULL));


--
-- Name: uq_actions_contract_source_rule; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_actions_contract_source_rule ON public.actions USING btree (contract_id, source_rule) WHERE ((contract_id IS NOT NULL) AND (source_rule IS NOT NULL));


--
-- Name: uq_actions_deal_play; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_actions_deal_play ON public.actions USING btree (deal_id, playbook_play_id) WHERE ((deal_id IS NOT NULL) AND (playbook_play_id IS NOT NULL));


--
-- Name: uq_actions_deal_source_rule; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_actions_deal_source_rule ON public.actions USING btree (deal_id, source_rule) WHERE ((deal_id IS NOT NULL) AND (source_rule IS NOT NULL));


--
-- Name: uq_actions_handover_play; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_actions_handover_play ON public.actions USING btree (handover_id, playbook_play_id) WHERE ((handover_id IS NOT NULL) AND (playbook_play_id IS NOT NULL));


--
-- Name: uq_actions_handover_rule; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_actions_handover_rule ON public.actions USING btree (handover_id, source_rule) WHERE ((handover_id IS NOT NULL) AND (source_rule IS NOT NULL));


--
-- Name: uq_aie_org_provider_dedupe; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_aie_org_provider_dedupe ON public.activity_inflow_events USING btree (org_id, provider, dedupe_key);


--
-- Name: uq_boq_items_code; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_boq_items_code ON public.boq_items USING btree (boq_id, item_code) WHERE (item_code IS NOT NULL);


--
-- Name: uq_boq_progress_one_reversal; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_boq_progress_one_reversal ON public.boq_progress USING btree (reverses_id) WHERE (reverses_id IS NOT NULL);


--
-- Name: uq_boqs_one_live_per_project; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_boqs_one_live_per_project ON public.boqs USING btree (handover_id) WHERE (status <> 'archived'::text);


--
-- Name: uq_cfd_org_campaign_target_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_cfd_org_campaign_target_key ON public.custom_field_defs USING btree (org_id, campaign_id, target_entity, field_key) WHERE (campaign_id IS NOT NULL);


--
-- Name: uq_cfd_org_target_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_cfd_org_target_key ON public.custom_field_defs USING btree (org_id, target_entity, field_key) WHERE (campaign_id IS NULL);


--
-- Name: uq_comm_stewards_active; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_comm_stewards_active ON public.communication_stewards USING btree (org_id, user_id) WHERE (revoked_at IS NULL);


--
-- Name: uq_connection_job_events_dedup; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_connection_job_events_dedup ON public.connection_job_events USING btree (org_id, dedup_key) WHERE (dedup_key IS NOT NULL);


--
-- Name: uq_crm_connections_client_level; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_crm_connections_client_level ON public.crm_connections USING btree (org_id, client_id, crm_type) WHERE (client_id IS NOT NULL);


--
-- Name: uq_crm_connections_org_level; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_crm_connections_org_level ON public.crm_connections USING btree (org_id, crm_type) WHERE (client_id IS NULL);


--
-- Name: uq_dhd_grain; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_dhd_grain ON public.domain_health_daily USING btree (org_id, domain, metric_date, source);


--
-- Name: uq_dwi_owner_play; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_dwi_owner_play ON public.daily_work_items USING btree (owner_user_id, play_instance_id) WHERE (play_instance_id IS NOT NULL);


--
-- Name: uq_dwme_entry_outstanding; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_dwme_entry_outstanding ON public.daily_work_move_entries USING btree (entry_id) WHERE (outcome = ANY (ARRAY['pending'::text, 'left_out_too_long'::text]));


--
-- Name: uq_dwmr_one_open_per_item; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_dwmr_one_open_per_item ON public.daily_work_move_requests USING btree (item_id) WHERE is_open;


--
-- Name: uq_ecf_entity_field_campaign; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_ecf_entity_field_campaign ON public.entity_custom_fields USING btree (org_id, entity_type, entity_id, field_key, campaign_id) WHERE (campaign_id IS NOT NULL);


--
-- Name: uq_ecf_entity_field_durable; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_ecf_entity_field_durable ON public.entity_custom_fields USING btree (org_id, entity_type, entity_id, field_key) WHERE (campaign_id IS NULL);


--
-- Name: uq_ede_ndr_recipient; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_ede_ndr_recipient ON public.email_delivery_events USING btree (org_id, ndr_external_id, failed_recipient) WHERE (ndr_external_id IS NOT NULL);


--
-- Name: uq_entity_signals_org_entity_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_entity_signals_org_entity_key ON public.entity_signals USING btree (org_id, entity_type, entity_id, key);


--
-- Name: uq_holiday_calendars_one_default; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_holiday_calendars_one_default ON public.holiday_calendars USING btree (org_id) WHERE is_default;


--
-- Name: uq_linkedin_connections_identity; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_linkedin_connections_identity ON public.linkedin_connections USING btree (org_id, owner_id, identity_key);


--
-- Name: uq_list_signal_mappings_org_name; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_list_signal_mappings_org_name ON public.list_signal_mappings USING btree (org_id, lower((name)::text)) WHERE active;


--
-- Name: uq_module_req_pending; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_module_req_pending ON public.module_access_requests USING btree (org_id, user_id, module_key) WHERE (status = 'pending'::text);


--
-- Name: uq_msteams_conversations_graph; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_msteams_conversations_graph ON public.msteams_conversations USING btree (connection_id, graph_id);


--
-- Name: uq_msteams_messages_graph; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_msteams_messages_graph ON public.msteams_messages USING btree (org_id, graph_message_id);


--
-- Name: uq_msteams_participants; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_msteams_participants ON public.msteams_conversation_participants USING btree (conversation_id, entra_object_id);


--
-- Name: uq_msteams_subscription_resource; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_msteams_subscription_resource ON public.msteams_subscriptions USING btree (org_id, graph_id) WHERE (status = ANY (ARRAY['active'::text, 'expiring'::text]));


--
-- Name: uq_msteams_threads_root; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_msteams_threads_root ON public.msteams_threads USING btree (conversation_id, root_graph_id);


--
-- Name: uq_org_email_domain; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_org_email_domain ON public.org_email_domains USING btree (org_id, lower(domain));


--
-- Name: uq_org_functions_org_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_org_functions_org_key ON public.org_functions USING btree (org_id, key);


--
-- Name: uq_org_whatsapp_accounts_phone_number_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_org_whatsapp_accounts_phone_number_id ON public.org_whatsapp_accounts USING btree (phone_number_id);


--
-- Name: INDEX uq_org_whatsapp_accounts_phone_number_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON INDEX public.uq_org_whatsapp_accounts_phone_number_id IS 'Guarantees webhook attribution by phone_number_id is unambiguous — a Meta number belongs to at most one org.';


--
-- Name: uq_org_whatsapp_accounts_waba_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_org_whatsapp_accounts_waba_id ON public.org_whatsapp_accounts USING btree (waba_id);


--
-- Name: INDEX uq_org_whatsapp_accounts_waba_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON INDEX public.uq_org_whatsapp_accounts_waba_id IS 'Guarantees template-status webhook attribution by waba_id is unambiguous — a WABA belongs to at most one org.';


--
-- Name: uq_pactions_prospect_play; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_pactions_prospect_play ON public.prospecting_actions USING btree (prospect_id, play_id) WHERE ((prospect_id IS NOT NULL) AND (play_id IS NOT NULL));


--
-- Name: uq_pactions_prospect_source_rule; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_pactions_prospect_source_rule ON public.prospecting_actions USING btree (prospect_id, source_rule) WHERE ((prospect_id IS NOT NULL) AND (source_rule IS NOT NULL));


--
-- Name: uq_pi_finding; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_pi_finding ON public.prospecting_insights USING btree (org_id, metric, cause_code, segment_hash);


--
-- Name: uq_play_evidence_live; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_play_evidence_live ON public.play_evidence USING btree (project_play_instance_id, whatsapp_message_id) WHERE ((revoked_at IS NULL) AND (whatsapp_message_id IS NOT NULL));


--
-- Name: uq_play_roles_one_owner; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_play_roles_one_owner ON public.playbook_play_roles USING btree (play_id) WHERE (ownership_type = 'owner'::text);


--
-- Name: uq_pmd_grain; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_pmd_grain ON public.prospecting_metric_daily USING btree (org_id, metric_date, campaign_id, sequence_id, sequence_step_id, channel, sender_account_id, owner_id, fit_band, variant_key);


--
-- Name: uq_project_folders_upload_target; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_project_folders_upload_target ON public.project_folders USING btree (handover_id) WHERE is_upload_target;


--
-- Name: uq_prompts_user_org_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_prompts_user_org_key ON public.prompts USING btree (user_id, org_id, key);


--
-- Name: uq_prospect_phones_one_primary; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_prospect_phones_one_primary ON public.prospect_phones USING btree (prospect_id) WHERE is_primary;


--
-- Name: uq_prospect_phones_prospect_phone; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_prospect_phones_prospect_phone ON public.prospect_phones USING btree (prospect_id, phone);


--
-- Name: uq_seq_step_logs_fired; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_seq_step_logs_fired ON public.sequence_step_logs USING btree (enrollment_id, sequence_step_id) WHERE ((status)::text = ANY ((ARRAY['scheduled'::character varying, 'sending'::character varying, 'sent'::character varying, 'completed'::character varying, 'replied'::character varying])::text[]));


--
-- Name: uq_seq_step_logs_pending; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_seq_step_logs_pending ON public.sequence_step_logs USING btree (enrollment_id, sequence_step_id) WHERE ((status)::text = ANY (ARRAY['scheduled'::text, 'sending'::text]));


--
-- Name: uq_sexp_one_running; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_sexp_one_running ON public.sequence_experiments USING btree (sequence_id) WHERE (status = 'running'::text);


--
-- Name: uq_signal_defs_org_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_signal_defs_org_key ON public.signal_defs USING btree (org_id, key);


--
-- Name: uq_skill_bundles_org; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_skill_bundles_org ON public.skill_bundles USING btree (owner_org_id, name, version) WHERE ((scope)::text = 'org'::text);


--
-- Name: uq_skill_bundles_platform; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_skill_bundles_platform ON public.skill_bundles USING btree (name, version) WHERE ((scope)::text = 'platform'::text);


--
-- Name: uq_ssv_exp_step_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_ssv_exp_step_key ON public.sequence_step_variants USING btree (experiment_id, sequence_step_id, variant_key);


--
-- Name: uq_storage_files_project_ref; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_storage_files_project_ref ON public.storage_files USING btree (org_id, provider, provider_file_id) WHERE (handover_id IS NOT NULL);


--
-- Name: uq_target_profiles_org_name; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_target_profiles_org_name ON public.target_profiles USING btree (org_id, lower((name)::text)) WHERE active;


--
-- Name: uq_td_hostname; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_td_hostname ON public.tracking_domains USING btree (hostname);


--
-- Name: uq_user_linkedin_seats_org_slug; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_user_linkedin_seats_org_slug ON public.user_linkedin_seats USING btree (org_id, lower(public_identifier));


--
-- Name: uq_user_prompts_user_org_type; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_user_prompts_user_org_type ON public.user_prompts USING btree (user_id, org_id, template_type);


--
-- Name: uq_users_email_lower; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_users_email_lower ON public.users USING btree (lower((email)::text));


--
-- Name: uq_users_whatsapp_phone_org; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_users_whatsapp_phone_org ON public.users USING btree (org_id, whatsapp_phone) WHERE (whatsapp_phone IS NOT NULL);


--
-- Name: uq_wa_capture_requests_open; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_wa_capture_requests_open ON public.whatsapp_capture_requests USING btree (session_group_id) WHERE (status = 'pending'::text);


--
-- Name: uq_wa_group_members; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_wa_group_members ON public.whatsapp_session_group_members USING btree (session_group_id, user_id);


--
-- Name: uq_wa_messages_wamid; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_wa_messages_wamid ON public.whatsapp_messages USING btree (org_id, wa_message_id) WHERE (wa_message_id IS NOT NULL);


--
-- Name: uq_wa_participants; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_wa_participants ON public.whatsapp_thread_participants USING btree (thread_id, wa_phone);


--
-- Name: uq_wa_session_groups_jid; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_wa_session_groups_jid ON public.whatsapp_session_groups USING btree (session_id, group_jid);


--
-- Name: uq_wa_sessions_org; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_wa_sessions_org ON public.whatsapp_sessions USING btree (org_id) WHERE (status <> 'disabled'::text);


--
-- Name: uq_wa_templates_org_name_lang; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_wa_templates_org_name_lang ON public.whatsapp_templates USING btree (org_id, name, language);


--
-- Name: uq_wa_threads_direct; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_wa_threads_direct ON public.whatsapp_threads USING btree (org_id, wa_phone) WHERE (kind = 'direct'::text);


--
-- Name: uq_wa_threads_group; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_wa_threads_group ON public.whatsapp_threads USING btree (org_id, wa_group_id) WHERE (kind = 'group'::text);


--
-- Name: idx_ce_contact; Type: INDEX; Schema: stg; Owner: -
--

CREATE INDEX idx_ce_contact ON stg.contact_emails USING btree (mongo_contact_id);


--
-- Name: idx_ce_email; Type: INDEX; Schema: stg; Owner: -
--

CREATE INDEX idx_ce_email ON stg.contact_emails USING btree (email);


--
-- Name: idx_ecm_contact; Type: INDEX; Schema: stg; Owner: -
--

CREATE INDEX idx_ecm_contact ON stg.email_contact_match USING btree (contact_id);


--
-- Name: idx_ecm_ts; Type: INDEX; Schema: stg; Owner: -
--

CREATE INDEX idx_ecm_ts ON stg.email_contact_match USING btree (ts);


--
-- Name: idx_map_user_mongo; Type: INDEX; Schema: stg; Owner: -
--

CREATE INDEX idx_map_user_mongo ON stg.map_user USING btree (mongo_id);


--
-- Name: idx_twc_contact; Type: INDEX; Schema: stg; Owner: -
--

CREATE INDEX idx_twc_contact ON stg.target_workspace_contacts USING btree (contact_id);


--
-- Name: linkedin_profiles linkedin_profiles_set_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER linkedin_profiles_set_updated_at BEFORE UPDATE ON public.linkedin_profiles FOR EACH ROW EXECUTE FUNCTION public.trg_linkedin_profiles_set_updated_at();


--
-- Name: straps straps_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER straps_updated_at BEFORE UPDATE ON public.straps FOR EACH ROW EXECUTE FUNCTION public.trg_straps_updated_at();


--
-- Name: activity_inflow_events trg_aie_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_aie_updated_at BEFORE UPDATE ON public.activity_inflow_events FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: baseline_snapshots trg_baseline_snapshots_freeze; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_baseline_snapshots_freeze BEFORE DELETE OR UPDATE ON public.baseline_snapshots FOR EACH ROW EXECUTE FUNCTION public.reject_frozen_mutation();


--
-- Name: boq_progress trg_boq_progress_append_only; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_boq_progress_append_only BEFORE UPDATE ON public.boq_progress FOR EACH ROW EXECUTE FUNCTION public.boq_progress_append_only();


--
-- Name: custom_field_defs trg_cfd_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_cfd_updated_at BEFORE UPDATE ON public.custom_field_defs FOR EACH ROW EXECUTE FUNCTION public.update_entity_custom_fields_updated_at();


--
-- Name: whatsapp_messages trg_clear_session_media_ref; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_clear_session_media_ref BEFORE INSERT OR UPDATE OF media_status ON public.whatsapp_messages FOR EACH ROW EXECUTE FUNCTION public.clear_session_media_ref();


--
-- Name: project_play_instances trg_close_daily_work_items_for_play; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_close_daily_work_items_for_play AFTER UPDATE OF status ON public.project_play_instances FOR EACH ROW EXECUTE FUNCTION public.close_daily_work_items_for_play();


--
-- Name: sales_handovers trg_close_daily_work_items_for_project; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_close_daily_work_items_for_project AFTER UPDATE OF status, retired_at ON public.sales_handovers FOR EACH ROW EXECUTE FUNCTION public.close_daily_work_items_for_project();


--
-- Name: contracts trg_contracts_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_contracts_updated_at BEFORE UPDATE ON public.contracts FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: crm_schema_snapshots trg_crm_schema_snapshots_freeze; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_crm_schema_snapshots_freeze BEFORE DELETE OR UPDATE ON public.crm_schema_snapshots FOR EACH ROW EXECUTE FUNCTION public.reject_frozen_mutation();


--
-- Name: contract_workflow_config trg_cwc_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_cwc_updated_at BEFORE UPDATE ON public.contract_workflow_config FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: deal_products trg_deal_products_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_deal_products_updated BEFORE UPDATE ON public.deal_products FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: entity_custom_fields trg_ecf_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_ecf_updated_at BEFORE UPDATE ON public.entity_custom_fields FOR EACH ROW EXECUTE FUNCTION public.update_entity_custom_fields_updated_at();


--
-- Name: entity_signals trg_entity_signals_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_entity_signals_updated_at BEFORE UPDATE ON public.entity_signals FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: list_signal_mappings trg_list_signal_mappings_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_list_signal_mappings_updated_at BEFORE UPDATE ON public.list_signal_mappings FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: org_functions trg_org_functions_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_org_functions_updated_at BEFORE UPDATE ON public.org_functions FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: org_integrations trg_org_integrations_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_org_integrations_updated_at BEFORE UPDATE ON public.org_integrations FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: organizations trg_organizations_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_organizations_updated_at BEFORE UPDATE ON public.organizations FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: play_evidence trg_play_evidence_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_play_evidence_immutable BEFORE UPDATE ON public.play_evidence FOR EACH ROW EXECUTE FUNCTION public.play_evidence_immutable();


--
-- Name: play_notes trg_play_notes_append_only; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_play_notes_append_only BEFORE UPDATE ON public.play_notes FOR EACH ROW EXECUTE FUNCTION public.play_notes_append_only();


--
-- Name: product_catalog trg_product_catalog_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_product_catalog_updated BEFORE UPDATE ON public.product_catalog FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: product_groups trg_product_groups_updated; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_product_groups_updated BEFORE UPDATE ON public.product_groups FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: project_stages trg_project_stages_touch; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_project_stages_touch BEFORE UPDATE ON public.project_stages FOR EACH ROW EXECUTE FUNCTION public.project_stages_touch();


--
-- Name: prospect_notes trg_prospect_notes_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_prospect_notes_immutable BEFORE UPDATE ON public.prospect_notes FOR EACH ROW EXECUTE FUNCTION public.prospect_notes_reject_update();


--
-- Name: prospecting_campaigns trg_prospecting_campaigns_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_prospecting_campaigns_updated_at BEFORE UPDATE ON public.prospecting_campaigns FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: prospects trg_prospects_inherit_campaign_client; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_prospects_inherit_campaign_client BEFORE INSERT OR UPDATE OF campaign_id ON public.prospects FOR EACH ROW EXECUTE FUNCTION public.trg_prospects_inherit_campaign_client();


--
-- Name: project_play_assignees trg_protect_play_owner_assignee; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_protect_play_owner_assignee BEFORE DELETE ON public.project_play_assignees FOR EACH ROW EXECUTE FUNCTION public.protect_play_owner_assignee();


--
-- Name: sales_handovers trg_reschedule_go_live; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_reschedule_go_live AFTER UPDATE OF go_live_date ON public.sales_handovers FOR EACH ROW EXECUTE FUNCTION public.reschedule_go_live_anchored_plays();


--
-- Name: signal_defs trg_signal_defs_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_signal_defs_updated_at BEFORE UPDATE ON public.signal_defs FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: actions trg_sync_action_completed; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_sync_action_completed BEFORE INSERT OR UPDATE OF status ON public.actions FOR EACH ROW EXECUTE FUNCTION public.sync_action_completed();


--
-- Name: deals trg_sync_deal_stage_type; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_sync_deal_stage_type BEFORE INSERT OR UPDATE OF stage ON public.deals FOR EACH ROW EXECUTE FUNCTION public.fn_sync_deal_stage_type();


--
-- Name: project_play_instances trg_sync_play_owner_assignee; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_sync_play_owner_assignee AFTER INSERT OR UPDATE OF owner_user_id ON public.project_play_instances FOR EACH ROW EXECUTE FUNCTION public.sync_play_owner_assignee();


--
-- Name: target_profiles trg_target_profiles_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_target_profiles_updated_at BEFORE UPDATE ON public.target_profiles FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: sales_handover_commitments trg_touch_shc; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_touch_shc BEFORE UPDATE ON public.sales_handover_commitments FOR EACH ROW EXECUTE FUNCTION public.touch_sales_handover_commitments();


--
-- Name: whatsapp_messages trg_wa_thread_window; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_wa_thread_window AFTER INSERT ON public.whatsapp_messages FOR EACH ROW EXECUTE FUNCTION public.touch_whatsapp_thread_window();


--
-- Name: action_config update_action_config_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER update_action_config_updated_at BEFORE UPDATE ON public.action_config FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: action_suggestions update_action_suggestions_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER update_action_suggestions_updated_at BEFORE UPDATE ON public.action_suggestions FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();


--
-- Name: account_hierarchy account_hierarchy_child_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_hierarchy
    ADD CONSTRAINT account_hierarchy_child_account_id_fkey FOREIGN KEY (child_account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;


--
-- Name: account_hierarchy account_hierarchy_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_hierarchy
    ADD CONSTRAINT account_hierarchy_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: account_hierarchy account_hierarchy_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_hierarchy
    ADD CONSTRAINT account_hierarchy_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: account_hierarchy account_hierarchy_parent_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_hierarchy
    ADD CONSTRAINT account_hierarchy_parent_account_id_fkey FOREIGN KEY (parent_account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;


--
-- Name: account_relationships account_relationships_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_relationships
    ADD CONSTRAINT account_relationships_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;


--
-- Name: account_relationships account_relationships_approved_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_relationships
    ADD CONSTRAINT account_relationships_approved_by_fkey FOREIGN KEY (approved_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: account_relationships account_relationships_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_relationships
    ADD CONSTRAINT account_relationships_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: account_relationships account_relationships_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_relationships
    ADD CONSTRAINT account_relationships_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: account_team_members account_team_members_account_team_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_team_members
    ADD CONSTRAINT account_team_members_account_team_id_fkey FOREIGN KEY (account_team_id) REFERENCES public.account_teams(id) ON DELETE CASCADE;


--
-- Name: account_team_members account_team_members_contact_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_team_members
    ADD CONSTRAINT account_team_members_contact_id_fkey FOREIGN KEY (contact_id) REFERENCES public.contacts(id) ON DELETE CASCADE;


--
-- Name: account_team_members account_team_members_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_team_members
    ADD CONSTRAINT account_team_members_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: account_teams account_teams_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_teams
    ADD CONSTRAINT account_teams_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;


--
-- Name: account_teams account_teams_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_teams
    ADD CONSTRAINT account_teams_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: account_teams account_teams_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_teams
    ADD CONSTRAINT account_teams_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: account_teams account_teams_parent_team_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_teams
    ADD CONSTRAINT account_teams_parent_team_id_fkey FOREIGN KEY (parent_team_id) REFERENCES public.account_teams(id) ON DELETE SET NULL;


--
-- Name: accounts accounts_client_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_client_id_fkey FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE SET NULL;


--
-- Name: accounts accounts_owner_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_owner_id_fkey FOREIGN KEY (owner_id) REFERENCES public.users(id);


--
-- Name: accounts accounts_sla_tier_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_sla_tier_id_fkey FOREIGN KEY (sla_tier_id) REFERENCES public.sla_tiers(id) ON DELETE SET NULL;


--
-- Name: action_config action_config_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.action_config
    ADD CONSTRAINT action_config_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: action_suggestions action_suggestions_action_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.action_suggestions
    ADD CONSTRAINT action_suggestions_action_id_fkey FOREIGN KEY (action_id) REFERENCES public.actions(id) ON DELETE CASCADE;


--
-- Name: action_suggestions action_suggestions_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.action_suggestions
    ADD CONSTRAINT action_suggestions_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: actions actions_case_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.actions
    ADD CONSTRAINT actions_case_id_fkey FOREIGN KEY (case_id) REFERENCES public.cases(id) ON DELETE CASCADE;


--
-- Name: actions actions_completed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.actions
    ADD CONSTRAINT actions_completed_by_fkey FOREIGN KEY (completed_by) REFERENCES public.users(id);


--
-- Name: actions actions_contact_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.actions
    ADD CONSTRAINT actions_contact_id_fkey FOREIGN KEY (contact_id) REFERENCES public.contacts(id);


--
-- Name: actions actions_contract_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.actions
    ADD CONSTRAINT actions_contract_id_fkey FOREIGN KEY (contract_id) REFERENCES public.contracts(id) ON DELETE SET NULL;


--
-- Name: actions actions_deal_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.actions
    ADD CONSTRAINT actions_deal_id_fkey FOREIGN KEY (deal_id) REFERENCES public.deals(id) ON DELETE CASCADE;


--
-- Name: actions actions_handover_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.actions
    ADD CONSTRAINT actions_handover_id_fkey FOREIGN KEY (handover_id) REFERENCES public.sales_handovers(id) ON DELETE CASCADE;


--
-- Name: actions actions_intended_role_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.actions
    ADD CONSTRAINT actions_intended_role_id_fkey FOREIGN KEY (intended_role_id) REFERENCES public.org_roles(id) ON DELETE SET NULL;


--
-- Name: actions actions_playbook_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.actions
    ADD CONSTRAINT actions_playbook_id_fkey FOREIGN KEY (playbook_id) REFERENCES public.playbooks(id) ON DELETE SET NULL;


--
-- Name: actions actions_playbook_play_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.actions
    ADD CONSTRAINT actions_playbook_play_id_fkey FOREIGN KEY (playbook_play_id) REFERENCES public.playbook_plays(id) ON DELETE RESTRICT;


--
-- Name: actions actions_strap_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.actions
    ADD CONSTRAINT actions_strap_id_fkey FOREIGN KEY (strap_id) REFERENCES public.straps(id);


--
-- Name: actions actions_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.actions
    ADD CONSTRAINT actions_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: activity_inflow_events activity_inflow_events_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activity_inflow_events
    ADD CONSTRAINT activity_inflow_events_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: activity_inflow_events activity_inflow_events_reviewed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activity_inflow_events
    ADD CONSTRAINT activity_inflow_events_reviewed_by_fkey FOREIGN KEY (reviewed_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: agent_proposals agent_proposals_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.agent_proposals
    ADD CONSTRAINT agent_proposals_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id);


--
-- Name: agent_proposals agent_proposals_action_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.agent_proposals
    ADD CONSTRAINT agent_proposals_action_id_fkey FOREIGN KEY (action_id) REFERENCES public.actions(id);


--
-- Name: agent_proposals agent_proposals_contact_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.agent_proposals
    ADD CONSTRAINT agent_proposals_contact_id_fkey FOREIGN KEY (contact_id) REFERENCES public.contacts(id);


--
-- Name: agent_proposals agent_proposals_deal_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.agent_proposals
    ADD CONSTRAINT agent_proposals_deal_id_fkey FOREIGN KEY (deal_id) REFERENCES public.deals(id);


--
-- Name: agent_proposals agent_proposals_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.agent_proposals
    ADD CONSTRAINT agent_proposals_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: agent_proposals agent_proposals_reviewed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.agent_proposals
    ADD CONSTRAINT agent_proposals_reviewed_by_fkey FOREIGN KEY (reviewed_by) REFERENCES public.users(id);


--
-- Name: agent_proposals agent_proposals_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.agent_proposals
    ADD CONSTRAINT agent_proposals_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: ai_budget_alerts ai_budget_alerts_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_budget_alerts
    ADD CONSTRAINT ai_budget_alerts_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: ai_budget_alerts ai_budget_alerts_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_budget_alerts
    ADD CONSTRAINT ai_budget_alerts_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: org_credentials ai_credentials_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_credentials
    ADD CONSTRAINT ai_credentials_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id);


--
-- Name: org_credentials ai_credentials_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_credentials
    ADD CONSTRAINT ai_credentials_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: org_credentials ai_credentials_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_credentials
    ADD CONSTRAINT ai_credentials_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: ai_kill_switch_log ai_kill_switch_log_changed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_kill_switch_log
    ADD CONSTRAINT ai_kill_switch_log_changed_by_fkey FOREIGN KEY (changed_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: ai_kill_switch_log ai_kill_switch_log_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_kill_switch_log
    ADD CONSTRAINT ai_kill_switch_log_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: ai_processing_log ai_processing_log_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_processing_log
    ADD CONSTRAINT ai_processing_log_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: ai_token_usage ai_token_usage_action_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_token_usage
    ADD CONSTRAINT ai_token_usage_action_id_fkey FOREIGN KEY (action_id) REFERENCES public.actions(id);


--
-- Name: ai_token_usage ai_token_usage_deal_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_token_usage
    ADD CONSTRAINT ai_token_usage_deal_id_fkey FOREIGN KEY (deal_id) REFERENCES public.deals(id);


--
-- Name: ai_token_usage ai_token_usage_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_token_usage
    ADD CONSTRAINT ai_token_usage_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: ai_token_usage ai_token_usage_proposal_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_token_usage
    ADD CONSTRAINT ai_token_usage_proposal_id_fkey FOREIGN KEY (proposal_id) REFERENCES public.agent_proposals(id);


--
-- Name: ai_token_usage ai_token_usage_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_token_usage
    ADD CONSTRAINT ai_token_usage_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: ai_user_budgets ai_user_budgets_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_user_budgets
    ADD CONSTRAINT ai_user_budgets_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: ai_user_budgets ai_user_budgets_updated_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_user_budgets
    ADD CONSTRAINT ai_user_budgets_updated_by_fkey FOREIGN KEY (updated_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: ai_user_budgets ai_user_budgets_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_user_budgets
    ADD CONSTRAINT ai_user_budgets_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: baseline_reports baseline_reports_client_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.baseline_reports
    ADD CONSTRAINT baseline_reports_client_id_fkey FOREIGN KEY (client_id) REFERENCES public.clients(id);


--
-- Name: baseline_reports baseline_reports_connection_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.baseline_reports
    ADD CONSTRAINT baseline_reports_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.crm_connections(id);


--
-- Name: baseline_reports baseline_reports_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.baseline_reports
    ADD CONSTRAINT baseline_reports_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: baseline_reports baseline_reports_snapshot_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.baseline_reports
    ADD CONSTRAINT baseline_reports_snapshot_id_fkey FOREIGN KEY (snapshot_id) REFERENCES public.baseline_snapshots(id);


--
-- Name: baseline_snapshots baseline_snapshots_client_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.baseline_snapshots
    ADD CONSTRAINT baseline_snapshots_client_id_fkey FOREIGN KEY (client_id) REFERENCES public.clients(id);


--
-- Name: baseline_snapshots baseline_snapshots_connection_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.baseline_snapshots
    ADD CONSTRAINT baseline_snapshots_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.crm_connections(id);


--
-- Name: baseline_snapshots baseline_snapshots_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.baseline_snapshots
    ADD CONSTRAINT baseline_snapshots_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: boq_items boq_items_boq_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boq_items
    ADD CONSTRAINT boq_items_boq_fkey FOREIGN KEY (boq_id) REFERENCES public.boqs(id) ON DELETE CASCADE;


--
-- Name: boq_items boq_items_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boq_items
    ADD CONSTRAINT boq_items_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id);


--
-- Name: boq_items boq_items_org_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boq_items
    ADD CONSTRAINT boq_items_org_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: boq_items boq_items_vendor_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boq_items
    ADD CONSTRAINT boq_items_vendor_fkey FOREIGN KEY (vendor_account_id) REFERENCES public.accounts(id) ON DELETE SET NULL;


--
-- Name: boq_progress boq_progress_item_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boq_progress
    ADD CONSTRAINT boq_progress_item_fkey FOREIGN KEY (boq_item_id) REFERENCES public.boq_items(id) ON DELETE CASCADE;


--
-- Name: CONSTRAINT boq_progress_item_fkey ON boq_progress; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON CONSTRAINT boq_progress_item_fkey ON public.boq_progress IS 'ON DELETE CASCADE, and now actually reachable (2026_122). Scoped to the deleted item: progress against any other bill item is untouched.';


--
-- Name: boq_progress boq_progress_org_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boq_progress
    ADD CONSTRAINT boq_progress_org_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: boq_progress boq_progress_recorded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boq_progress
    ADD CONSTRAINT boq_progress_recorded_by_fkey FOREIGN KEY (recorded_by) REFERENCES public.users(id);


--
-- Name: boq_progress boq_progress_reverses_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boq_progress
    ADD CONSTRAINT boq_progress_reverses_fkey FOREIGN KEY (reverses_id) REFERENCES public.boq_progress(id);


--
-- Name: boq_variations boq_variations_approved_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boq_variations
    ADD CONSTRAINT boq_variations_approved_by_fkey FOREIGN KEY (approved_by) REFERENCES public.users(id);


--
-- Name: boq_variations boq_variations_boq_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boq_variations
    ADD CONSTRAINT boq_variations_boq_fkey FOREIGN KEY (boq_id) REFERENCES public.boqs(id) ON DELETE CASCADE;


--
-- Name: boq_variations boq_variations_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boq_variations
    ADD CONSTRAINT boq_variations_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id);


--
-- Name: boq_variations boq_variations_item_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boq_variations
    ADD CONSTRAINT boq_variations_item_fkey FOREIGN KEY (boq_item_id) REFERENCES public.boq_items(id) ON DELETE SET NULL;


--
-- Name: boq_variations boq_variations_org_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boq_variations
    ADD CONSTRAINT boq_variations_org_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: boqs boqs_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boqs
    ADD CONSTRAINT boqs_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id);


--
-- Name: boqs boqs_handover_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boqs
    ADD CONSTRAINT boqs_handover_fkey FOREIGN KEY (handover_id) REFERENCES public.sales_handovers(id) ON DELETE CASCADE;


--
-- Name: boqs boqs_org_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.boqs
    ADD CONSTRAINT boqs_org_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: calendar_sync_history calendar_sync_history_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.calendar_sync_history
    ADD CONSTRAINT calendar_sync_history_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: calls calls_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.calls
    ADD CONSTRAINT calls_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;


--
-- Name: calls calls_client_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.calls
    ADD CONSTRAINT calls_client_id_fkey FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE SET NULL;


--
-- Name: calls calls_contact_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.calls
    ADD CONSTRAINT calls_contact_id_fkey FOREIGN KEY (contact_id) REFERENCES public.contacts(id) ON DELETE CASCADE;


--
-- Name: calls calls_deal_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.calls
    ADD CONSTRAINT calls_deal_id_fkey FOREIGN KEY (deal_id) REFERENCES public.deals(id) ON DELETE CASCADE;


--
-- Name: calls calls_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.calls
    ADD CONSTRAINT calls_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: calls calls_prospect_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.calls
    ADD CONSTRAINT calls_prospect_id_fkey FOREIGN KEY (prospect_id) REFERENCES public.prospects(id) ON DELETE CASCADE;


--
-- Name: calls calls_sequence_step_log_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.calls
    ADD CONSTRAINT calls_sequence_step_log_id_fkey FOREIGN KEY (sequence_step_log_id) REFERENCES public.sequence_step_logs(id) ON DELETE SET NULL;


--
-- Name: calls calls_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.calls
    ADD CONSTRAINT calls_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: case_notes case_notes_author_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_notes
    ADD CONSTRAINT case_notes_author_id_fkey FOREIGN KEY (author_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: case_notes case_notes_case_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_notes
    ADD CONSTRAINT case_notes_case_id_fkey FOREIGN KEY (case_id) REFERENCES public.cases(id) ON DELETE CASCADE;


--
-- Name: case_notes case_notes_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_notes
    ADD CONSTRAINT case_notes_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: case_plays case_plays_action_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_plays
    ADD CONSTRAINT case_plays_action_id_fkey FOREIGN KEY (action_id) REFERENCES public.actions(id) ON DELETE SET NULL;


--
-- Name: case_plays case_plays_assigned_role_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_plays
    ADD CONSTRAINT case_plays_assigned_role_id_fkey FOREIGN KEY (assigned_role_id) REFERENCES public.org_roles(id) ON DELETE SET NULL;


--
-- Name: case_plays case_plays_assigned_to_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_plays
    ADD CONSTRAINT case_plays_assigned_to_fkey FOREIGN KEY (assigned_to) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: case_plays case_plays_case_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_plays
    ADD CONSTRAINT case_plays_case_id_fkey FOREIGN KEY (case_id) REFERENCES public.cases(id) ON DELETE CASCADE;


--
-- Name: case_plays case_plays_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_plays
    ADD CONSTRAINT case_plays_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: case_plays case_plays_play_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_plays
    ADD CONSTRAINT case_plays_play_id_fkey FOREIGN KEY (play_id) REFERENCES public.playbook_plays(id) ON DELETE RESTRICT;


--
-- Name: case_status_history case_status_history_case_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_status_history
    ADD CONSTRAINT case_status_history_case_id_fkey FOREIGN KEY (case_id) REFERENCES public.cases(id) ON DELETE CASCADE;


--
-- Name: case_status_history case_status_history_changed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_status_history
    ADD CONSTRAINT case_status_history_changed_by_fkey FOREIGN KEY (changed_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: case_status_history case_status_history_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_status_history
    ADD CONSTRAINT case_status_history_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: cases cases_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cases
    ADD CONSTRAINT cases_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE SET NULL;


--
-- Name: cases cases_assigned_team_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cases
    ADD CONSTRAINT cases_assigned_team_id_fkey FOREIGN KEY (assigned_team_id) REFERENCES public.teams(id) ON DELETE SET NULL;


--
-- Name: cases cases_assigned_to_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cases
    ADD CONSTRAINT cases_assigned_to_fkey FOREIGN KEY (assigned_to) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: cases cases_client_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cases
    ADD CONSTRAINT cases_client_id_fkey FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE SET NULL;


--
-- Name: cases cases_contact_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cases
    ADD CONSTRAINT cases_contact_id_fkey FOREIGN KEY (contact_id) REFERENCES public.contacts(id) ON DELETE SET NULL;


--
-- Name: cases cases_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cases
    ADD CONSTRAINT cases_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: cases cases_deal_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cases
    ADD CONSTRAINT cases_deal_id_fkey FOREIGN KEY (deal_id) REFERENCES public.deals(id) ON DELETE SET NULL;


--
-- Name: cases cases_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cases
    ADD CONSTRAINT cases_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: cases cases_playbook_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cases
    ADD CONSTRAINT cases_playbook_id_fkey FOREIGN KEY (playbook_id) REFERENCES public.playbooks(id) ON DELETE SET NULL;


--
-- Name: cases cases_sla_tier_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cases
    ADD CONSTRAINT cases_sla_tier_id_fkey FOREIGN KEY (sla_tier_id) REFERENCES public.sla_tiers(id) ON DELETE SET NULL;


--
-- Name: client_activities client_activities_client_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_activities
    ADD CONSTRAINT client_activities_client_id_fkey FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;


--
-- Name: client_activities client_activities_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_activities
    ADD CONSTRAINT client_activities_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: client_portal_users client_portal_users_client_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_portal_users
    ADD CONSTRAINT client_portal_users_client_id_fkey FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;


--
-- Name: client_team_members client_team_members_assigned_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_team_members
    ADD CONSTRAINT client_team_members_assigned_by_fkey FOREIGN KEY (assigned_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: client_team_members client_team_members_client_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_team_members
    ADD CONSTRAINT client_team_members_client_id_fkey FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;


--
-- Name: client_team_members client_team_members_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.client_team_members
    ADD CONSTRAINT client_team_members_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: clients clients_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.clients
    ADD CONSTRAINT clients_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE SET NULL;


--
-- Name: clients clients_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.clients
    ADD CONSTRAINT clients_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: clients clients_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.clients
    ADD CONSTRAINT clients_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: communication_stewards communication_stewards_granted_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.communication_stewards
    ADD CONSTRAINT communication_stewards_granted_by_fkey FOREIGN KEY (granted_by) REFERENCES public.users(id);


--
-- Name: communication_stewards communication_stewards_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.communication_stewards
    ADD CONSTRAINT communication_stewards_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: communication_stewards communication_stewards_revoked_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.communication_stewards
    ADD CONSTRAINT communication_stewards_revoked_by_fkey FOREIGN KEY (revoked_by) REFERENCES public.users(id);


--
-- Name: communication_stewards communication_stewards_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.communication_stewards
    ADD CONSTRAINT communication_stewards_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: competitors competitors_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.competitors
    ADD CONSTRAINT competitors_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: contact_activities contact_activities_contact_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contact_activities
    ADD CONSTRAINT contact_activities_contact_id_fkey FOREIGN KEY (contact_id) REFERENCES public.contacts(id) ON DELETE CASCADE;


--
-- Name: contact_activities contact_activities_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contact_activities
    ADD CONSTRAINT contact_activities_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: contact_dotted_lines contact_dotted_lines_contact_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contact_dotted_lines
    ADD CONSTRAINT contact_dotted_lines_contact_id_fkey FOREIGN KEY (contact_id) REFERENCES public.contacts(id) ON DELETE CASCADE;


--
-- Name: contact_dotted_lines contact_dotted_lines_dotted_manager_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contact_dotted_lines
    ADD CONSTRAINT contact_dotted_lines_dotted_manager_id_fkey FOREIGN KEY (dotted_manager_id) REFERENCES public.contacts(id) ON DELETE CASCADE;


--
-- Name: contact_dotted_lines contact_dotted_lines_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contact_dotted_lines
    ADD CONSTRAINT contact_dotted_lines_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: contact_identities contact_identities_canonical_contact_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contact_identities
    ADD CONSTRAINT contact_identities_canonical_contact_id_fkey FOREIGN KEY (canonical_contact_id) REFERENCES public.contacts(id) ON DELETE CASCADE;


--
-- Name: contact_identities contact_identities_canonical_prospect_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contact_identities
    ADD CONSTRAINT contact_identities_canonical_prospect_id_fkey FOREIGN KEY (canonical_prospect_id) REFERENCES public.prospects(id) ON DELETE CASCADE;


--
-- Name: contact_identities contact_identities_confirmed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contact_identities
    ADD CONSTRAINT contact_identities_confirmed_by_fkey FOREIGN KEY (confirmed_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: contact_identities contact_identities_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contact_identities
    ADD CONSTRAINT contact_identities_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: contact_roles contact_roles_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contact_roles
    ADD CONSTRAINT contact_roles_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: contacts contacts_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contacts
    ADD CONSTRAINT contacts_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;


--
-- Name: contacts contacts_converted_from_prospect_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contacts
    ADD CONSTRAINT contacts_converted_from_prospect_id_fkey FOREIGN KEY (converted_from_prospect_id) REFERENCES public.prospects(id);


--
-- Name: contacts contacts_email_snoozed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contacts
    ADD CONSTRAINT contacts_email_snoozed_by_fkey FOREIGN KEY (email_snoozed_by) REFERENCES public.users(id);


--
-- Name: contacts contacts_reports_to_contact_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contacts
    ADD CONSTRAINT contacts_reports_to_contact_id_fkey FOREIGN KEY (reports_to_contact_id) REFERENCES public.contacts(id) ON DELETE SET NULL;


--
-- Name: contacts contacts_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contacts
    ADD CONSTRAINT contacts_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: contract_approval_config contract_approval_config_approver_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_approval_config
    ADD CONSTRAINT contract_approval_config_approver_user_id_fkey FOREIGN KEY (approver_user_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: contract_approvals contract_approvals_approver_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_approvals
    ADD CONSTRAINT contract_approvals_approver_user_id_fkey FOREIGN KEY (approver_user_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: contract_approvals contract_approvals_contract_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_approvals
    ADD CONSTRAINT contract_approvals_contract_id_fkey FOREIGN KEY (contract_id) REFERENCES public.contracts(id) ON DELETE CASCADE;


--
-- Name: contract_document_versions contract_document_versions_contract_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_document_versions
    ADD CONSTRAINT contract_document_versions_contract_id_fkey FOREIGN KEY (contract_id) REFERENCES public.contracts(id) ON DELETE CASCADE;


--
-- Name: contract_document_versions contract_document_versions_uploaded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_document_versions
    ADD CONSTRAINT contract_document_versions_uploaded_by_fkey FOREIGN KEY (uploaded_by) REFERENCES public.users(id);


--
-- Name: contract_events contract_events_actor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_events
    ADD CONSTRAINT contract_events_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: contract_events contract_events_contract_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_events
    ADD CONSTRAINT contract_events_contract_id_fkey FOREIGN KEY (contract_id) REFERENCES public.contracts(id) ON DELETE CASCADE;


--
-- Name: contract_play_instances contract_play_instances_action_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_play_instances
    ADD CONSTRAINT contract_play_instances_action_id_fkey FOREIGN KEY (action_id) REFERENCES public.actions(id) ON DELETE SET NULL;


--
-- Name: contract_play_instances contract_play_instances_completed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_play_instances
    ADD CONSTRAINT contract_play_instances_completed_by_fkey FOREIGN KEY (completed_by) REFERENCES public.users(id);


--
-- Name: contract_play_instances contract_play_instances_contract_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_play_instances
    ADD CONSTRAINT contract_play_instances_contract_id_fkey FOREIGN KEY (contract_id) REFERENCES public.contracts(id) ON DELETE CASCADE;


--
-- Name: contract_play_instances contract_play_instances_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_play_instances
    ADD CONSTRAINT contract_play_instances_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: contract_play_instances contract_play_instances_play_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_play_instances
    ADD CONSTRAINT contract_play_instances_play_id_fkey FOREIGN KEY (play_id) REFERENCES public.playbook_plays(id) ON DELETE RESTRICT;


--
-- Name: contract_plays contract_plays_assigned_to_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_plays
    ADD CONSTRAINT contract_plays_assigned_to_fkey FOREIGN KEY (assigned_to) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: contract_plays contract_plays_completed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_plays
    ADD CONSTRAINT contract_plays_completed_by_fkey FOREIGN KEY (completed_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: contract_plays contract_plays_contract_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_plays
    ADD CONSTRAINT contract_plays_contract_id_fkey FOREIGN KEY (contract_id) REFERENCES public.contracts(id) ON DELETE CASCADE;


--
-- Name: contract_plays contract_plays_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_plays
    ADD CONSTRAINT contract_plays_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: contract_plays contract_plays_play_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_plays
    ADD CONSTRAINT contract_plays_play_id_fkey FOREIGN KEY (play_id) REFERENCES public.playbook_plays(id) ON DELETE RESTRICT;


--
-- Name: contract_plays contract_plays_playbook_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_plays
    ADD CONSTRAINT contract_plays_playbook_id_fkey FOREIGN KEY (playbook_id) REFERENCES public.playbooks(id) ON DELETE CASCADE;


--
-- Name: contract_signatories contract_signatories_contract_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_signatories
    ADD CONSTRAINT contract_signatories_contract_id_fkey FOREIGN KEY (contract_id) REFERENCES public.contracts(id) ON DELETE CASCADE;


--
-- Name: contract_templates contract_templates_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_templates
    ADD CONSTRAINT contract_templates_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: contract_templates contract_templates_uploaded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_templates
    ADD CONSTRAINT contract_templates_uploaded_by_fkey FOREIGN KEY (uploaded_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: contract_workflow_config contract_workflow_config_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract_workflow_config
    ADD CONSTRAINT contract_workflow_config_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: contracts contracts_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contracts
    ADD CONSTRAINT contracts_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id);


--
-- Name: contracts contracts_deal_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contracts
    ADD CONSTRAINT contracts_deal_id_fkey FOREIGN KEY (deal_id) REFERENCES public.deals(id) ON DELETE SET NULL;


--
-- Name: contracts contracts_legal_assignee_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contracts
    ADD CONSTRAINT contracts_legal_assignee_id_fkey FOREIGN KEY (legal_assignee_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: contracts contracts_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contracts
    ADD CONSTRAINT contracts_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: contracts contracts_owner_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contracts
    ADD CONSTRAINT contracts_owner_id_fkey FOREIGN KEY (owner_id) REFERENCES public.users(id);


--
-- Name: contracts contracts_parent_contract_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contracts
    ADD CONSTRAINT contracts_parent_contract_id_fkey FOREIGN KEY (parent_contract_id) REFERENCES public.contracts(id) ON DELETE SET NULL;


--
-- Name: contracts contracts_playbook_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contracts
    ADD CONSTRAINT contracts_playbook_id_fkey FOREIGN KEY (playbook_id) REFERENCES public.playbooks(id) ON DELETE SET NULL;


--
-- Name: conversation_bindings conversation_bindings_bound_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.conversation_bindings
    ADD CONSTRAINT conversation_bindings_bound_account_id_fkey FOREIGN KEY (bound_account_id) REFERENCES public.accounts(id) ON DELETE SET NULL;


--
-- Name: conversation_bindings conversation_bindings_bound_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.conversation_bindings
    ADD CONSTRAINT conversation_bindings_bound_by_fkey FOREIGN KEY (bound_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: conversation_bindings conversation_bindings_handover_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.conversation_bindings
    ADD CONSTRAINT conversation_bindings_handover_id_fkey FOREIGN KEY (handover_id) REFERENCES public.sales_handovers(id) ON DELETE SET NULL;


--
-- Name: conversation_bindings conversation_bindings_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.conversation_bindings
    ADD CONSTRAINT conversation_bindings_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: conversation_project_candidates conversation_project_candidates_binding_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.conversation_project_candidates
    ADD CONSTRAINT conversation_project_candidates_binding_id_fkey FOREIGN KEY (binding_id) REFERENCES public.conversation_bindings(id) ON DELETE CASCADE;


--
-- Name: conversation_project_candidates conversation_project_candidates_declared_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.conversation_project_candidates
    ADD CONSTRAINT conversation_project_candidates_declared_by_fkey FOREIGN KEY (declared_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: conversation_project_candidates conversation_project_candidates_handover_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.conversation_project_candidates
    ADD CONSTRAINT conversation_project_candidates_handover_id_fkey FOREIGN KEY (handover_id) REFERENCES public.sales_handovers(id) ON DELETE CASCADE;


--
-- Name: conversation_project_candidates conversation_project_candidates_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.conversation_project_candidates
    ADD CONSTRAINT conversation_project_candidates_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: conversation_starters conversation_starters_contact_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.conversation_starters
    ADD CONSTRAINT conversation_starters_contact_id_fkey FOREIGN KEY (contact_id) REFERENCES public.contacts(id) ON DELETE CASCADE;


--
-- Name: crm_connections crm_connections_client_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.crm_connections
    ADD CONSTRAINT crm_connections_client_id_fkey FOREIGN KEY (client_id) REFERENCES public.clients(id);


--
-- Name: crm_connections crm_connections_integration_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.crm_connections
    ADD CONSTRAINT crm_connections_integration_id_fkey FOREIGN KEY (integration_id) REFERENCES public.org_integrations(id) ON DELETE SET NULL;


--
-- Name: crm_connections crm_connections_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.crm_connections
    ADD CONSTRAINT crm_connections_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: crm_schema_snapshots crm_schema_snapshots_client_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.crm_schema_snapshots
    ADD CONSTRAINT crm_schema_snapshots_client_id_fkey FOREIGN KEY (client_id) REFERENCES public.clients(id);


--
-- Name: crm_schema_snapshots crm_schema_snapshots_connection_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.crm_schema_snapshots
    ADD CONSTRAINT crm_schema_snapshots_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.crm_connections(id);


--
-- Name: crm_schema_snapshots crm_schema_snapshots_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.crm_schema_snapshots
    ADD CONSTRAINT crm_schema_snapshots_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: custom_field_defs custom_field_defs_campaign_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.custom_field_defs
    ADD CONSTRAINT custom_field_defs_campaign_id_fkey FOREIGN KEY (campaign_id) REFERENCES public.prospecting_campaigns(id) ON DELETE CASCADE;


--
-- Name: custom_field_defs custom_field_defs_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.custom_field_defs
    ADD CONSTRAINT custom_field_defs_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: daily_activity_types daily_activity_types_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_activity_types
    ADD CONSTRAINT daily_activity_types_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: daily_activity_types daily_activity_types_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_activity_types
    ADD CONSTRAINT daily_activity_types_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: daily_work_entries daily_work_entries_department_team_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_entries
    ADD CONSTRAINT daily_work_entries_department_team_id_fkey FOREIGN KEY (department_team_id) REFERENCES public.teams(id) ON DELETE SET NULL;


--
-- Name: daily_work_entries daily_work_entries_item_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_entries
    ADD CONSTRAINT daily_work_entries_item_id_fkey FOREIGN KEY (item_id) REFERENCES public.daily_work_items(id) ON DELETE CASCADE;


--
-- Name: daily_work_entries daily_work_entries_last_edited_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_entries
    ADD CONSTRAINT daily_work_entries_last_edited_by_fkey FOREIGN KEY (last_edited_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: daily_work_entries daily_work_entries_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_entries
    ADD CONSTRAINT daily_work_entries_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: daily_work_entries daily_work_entries_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_entries
    ADD CONSTRAINT daily_work_entries_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: daily_work_exceptions daily_work_exceptions_approved_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_exceptions
    ADD CONSTRAINT daily_work_exceptions_approved_by_fkey FOREIGN KEY (approved_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: daily_work_exceptions daily_work_exceptions_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_exceptions
    ADD CONSTRAINT daily_work_exceptions_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: daily_work_exceptions daily_work_exceptions_requested_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_exceptions
    ADD CONSTRAINT daily_work_exceptions_requested_by_fkey FOREIGN KEY (requested_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: daily_work_exceptions daily_work_exceptions_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_exceptions
    ADD CONSTRAINT daily_work_exceptions_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: daily_work_items daily_work_items_assigned_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_items
    ADD CONSTRAINT daily_work_items_assigned_by_fkey FOREIGN KEY (assigned_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: daily_work_items daily_work_items_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_items
    ADD CONSTRAINT daily_work_items_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: daily_work_items daily_work_items_department_team_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_items
    ADD CONSTRAINT daily_work_items_department_team_id_fkey FOREIGN KEY (department_team_id) REFERENCES public.teams(id) ON DELETE SET NULL;


--
-- Name: daily_work_items daily_work_items_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_items
    ADD CONSTRAINT daily_work_items_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: daily_work_items daily_work_items_owner_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_items
    ADD CONSTRAINT daily_work_items_owner_user_id_fkey FOREIGN KEY (owner_user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: daily_work_items daily_work_items_play_instance_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_items
    ADD CONSTRAINT daily_work_items_play_instance_fkey FOREIGN KEY (play_instance_id) REFERENCES public.project_play_instances(id);


--
-- Name: daily_work_move_approvals daily_work_move_approvals_decided_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_approvals
    ADD CONSTRAINT daily_work_move_approvals_decided_by_fkey FOREIGN KEY (decided_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: daily_work_move_approvals daily_work_move_approvals_existing_play_instance_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_approvals
    ADD CONSTRAINT daily_work_move_approvals_existing_play_instance_id_fkey FOREIGN KEY (existing_play_instance_id) REFERENCES public.project_play_instances(id) ON DELETE SET NULL;


--
-- Name: daily_work_move_approvals daily_work_move_approvals_handover_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_approvals
    ADD CONSTRAINT daily_work_move_approvals_handover_id_fkey FOREIGN KEY (handover_id) REFERENCES public.sales_handovers(id) ON DELETE CASCADE;


--
-- Name: daily_work_move_approvals daily_work_move_approvals_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_approvals
    ADD CONSTRAINT daily_work_move_approvals_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: daily_work_move_batches daily_work_move_batches_added_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_batches
    ADD CONSTRAINT daily_work_move_batches_added_by_fkey FOREIGN KEY (added_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: daily_work_move_batches daily_work_move_batches_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_batches
    ADD CONSTRAINT daily_work_move_batches_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: daily_work_move_batches daily_work_move_batches_request_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_batches
    ADD CONSTRAINT daily_work_move_batches_request_id_fkey FOREIGN KEY (request_id) REFERENCES public.daily_work_move_requests(id) ON DELETE CASCADE;


--
-- Name: daily_work_move_entries daily_work_move_entries_entry_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_entries
    ADD CONSTRAINT daily_work_move_entries_entry_id_fkey FOREIGN KEY (entry_id) REFERENCES public.daily_work_entries(id) ON DELETE SET NULL;


--
-- Name: daily_work_move_entries daily_work_move_entries_needs_edit_cleared_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_entries
    ADD CONSTRAINT daily_work_move_entries_needs_edit_cleared_by_fkey FOREIGN KEY (needs_edit_cleared_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: daily_work_move_entries daily_work_move_entries_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_entries
    ADD CONSTRAINT daily_work_move_entries_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: daily_work_move_entries daily_work_move_entries_target_entry_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_entries
    ADD CONSTRAINT daily_work_move_entries_target_entry_id_fkey FOREIGN KEY (target_entry_id) REFERENCES public.daily_work_entries(id) ON DELETE SET NULL;


--
-- Name: daily_work_move_entries daily_work_move_entries_unticked_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_entries
    ADD CONSTRAINT daily_work_move_entries_unticked_by_fkey FOREIGN KEY (unticked_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: daily_work_move_entries daily_work_move_entries_unticked_for_handover_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_entries
    ADD CONSTRAINT daily_work_move_entries_unticked_for_handover_id_fkey FOREIGN KEY (unticked_for_handover_id) REFERENCES public.sales_handovers(id) ON DELETE SET NULL;


--
-- Name: daily_work_move_requests daily_work_move_requests_item_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_requests
    ADD CONSTRAINT daily_work_move_requests_item_id_fkey FOREIGN KEY (item_id) REFERENCES public.daily_work_items(id) ON DELETE CASCADE;


--
-- Name: daily_work_move_requests daily_work_move_requests_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_requests
    ADD CONSTRAINT daily_work_move_requests_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: daily_work_move_requests daily_work_move_requests_owner_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_requests
    ADD CONSTRAINT daily_work_move_requests_owner_user_id_fkey FOREIGN KEY (owner_user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: daily_work_move_requests daily_work_move_requests_play_instance_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_requests
    ADD CONSTRAINT daily_work_move_requests_play_instance_id_fkey FOREIGN KEY (play_instance_id) REFERENCES public.project_play_instances(id);


--
-- Name: daily_work_move_requests daily_work_move_requests_recurring_decided_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_requests
    ADD CONSTRAINT daily_work_move_requests_recurring_decided_by_fkey FOREIGN KEY (recurring_decided_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: daily_work_move_requests daily_work_move_requests_requested_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_requests
    ADD CONSTRAINT daily_work_move_requests_requested_by_fkey FOREIGN KEY (requested_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: daily_work_move_requests daily_work_move_requests_target_handover_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_requests
    ADD CONSTRAINT daily_work_move_requests_target_handover_id_fkey FOREIGN KEY (target_handover_id) REFERENCES public.sales_handovers(id) ON DELETE CASCADE;


--
-- Name: daily_work_move_requests daily_work_move_requests_withdrawn_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_requests
    ADD CONSTRAINT daily_work_move_requests_withdrawn_by_fkey FOREIGN KEY (withdrawn_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: daily_work_schedules daily_work_schedules_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_schedules
    ADD CONSTRAINT daily_work_schedules_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: daily_work_schedules daily_work_schedules_holiday_calendar_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_schedules
    ADD CONSTRAINT daily_work_schedules_holiday_calendar_id_fkey FOREIGN KEY (holiday_calendar_id) REFERENCES public.holiday_calendars(id) ON DELETE SET NULL;


--
-- Name: daily_work_schedules daily_work_schedules_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_schedules
    ADD CONSTRAINT daily_work_schedules_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: daily_work_schedules daily_work_schedules_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_schedules
    ADD CONSTRAINT daily_work_schedules_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: deal_activities deal_activities_deal_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_activities
    ADD CONSTRAINT deal_activities_deal_id_fkey FOREIGN KEY (deal_id) REFERENCES public.deals(id) ON DELETE CASCADE;


--
-- Name: deal_activities deal_activities_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_activities
    ADD CONSTRAINT deal_activities_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: deal_contacts deal_contacts_contact_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_contacts
    ADD CONSTRAINT deal_contacts_contact_id_fkey FOREIGN KEY (contact_id) REFERENCES public.contacts(id) ON DELETE CASCADE;


--
-- Name: deal_contacts deal_contacts_deal_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_contacts
    ADD CONSTRAINT deal_contacts_deal_id_fkey FOREIGN KEY (deal_id) REFERENCES public.deals(id) ON DELETE CASCADE;


--
-- Name: deal_health_config deal_health_config_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_health_config
    ADD CONSTRAINT deal_health_config_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: deal_play_assignees deal_play_assignees_assigned_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_play_assignees
    ADD CONSTRAINT deal_play_assignees_assigned_by_fkey FOREIGN KEY (assigned_by) REFERENCES public.users(id);


--
-- Name: deal_play_assignees deal_play_assignees_instance_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_play_assignees
    ADD CONSTRAINT deal_play_assignees_instance_id_fkey FOREIGN KEY (instance_id) REFERENCES public.deal_play_instances(id) ON DELETE CASCADE;


--
-- Name: deal_play_assignees deal_play_assignees_role_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_play_assignees
    ADD CONSTRAINT deal_play_assignees_role_id_fkey FOREIGN KEY (role_id) REFERENCES public.org_roles(id) ON DELETE SET NULL;


--
-- Name: deal_play_assignees deal_play_assignees_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_play_assignees
    ADD CONSTRAINT deal_play_assignees_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: deal_play_instances deal_play_instances_action_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_play_instances
    ADD CONSTRAINT deal_play_instances_action_id_fkey FOREIGN KEY (action_id) REFERENCES public.actions(id) ON DELETE SET NULL;


--
-- Name: deal_play_instances deal_play_instances_completed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_play_instances
    ADD CONSTRAINT deal_play_instances_completed_by_fkey FOREIGN KEY (completed_by) REFERENCES public.users(id);


--
-- Name: deal_play_instances deal_play_instances_deal_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_play_instances
    ADD CONSTRAINT deal_play_instances_deal_id_fkey FOREIGN KEY (deal_id) REFERENCES public.deals(id) ON DELETE CASCADE;


--
-- Name: deal_play_instances deal_play_instances_handover_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_play_instances
    ADD CONSTRAINT deal_play_instances_handover_fkey FOREIGN KEY (handover_id) REFERENCES public.sales_handovers(id) ON DELETE CASCADE;


--
-- Name: deal_play_instances deal_play_instances_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_play_instances
    ADD CONSTRAINT deal_play_instances_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: deal_play_instances deal_play_instances_overridden_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_play_instances
    ADD CONSTRAINT deal_play_instances_overridden_by_fkey FOREIGN KEY (overridden_by) REFERENCES public.users(id);


--
-- Name: deal_play_instances deal_play_instances_owner_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_play_instances
    ADD CONSTRAINT deal_play_instances_owner_user_id_fkey FOREIGN KEY (owner_user_id) REFERENCES public.users(id);


--
-- Name: deal_play_instances deal_play_instances_play_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_play_instances
    ADD CONSTRAINT deal_play_instances_play_id_fkey FOREIGN KEY (play_id) REFERENCES public.playbook_plays(id) ON DELETE RESTRICT;


--
-- Name: deal_play_instances deal_play_instances_playbook_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_play_instances
    ADD CONSTRAINT deal_play_instances_playbook_id_fkey FOREIGN KEY (playbook_id) REFERENCES public.playbooks(id) ON DELETE SET NULL;


--
-- Name: deal_products deal_products_deal_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_products
    ADD CONSTRAINT deal_products_deal_id_fkey FOREIGN KEY (deal_id) REFERENCES public.deals(id) ON DELETE CASCADE;


--
-- Name: deal_products deal_products_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_products
    ADD CONSTRAINT deal_products_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: deal_products deal_products_product_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_products
    ADD CONSTRAINT deal_products_product_id_fkey FOREIGN KEY (product_id) REFERENCES public.product_catalog(id) ON DELETE SET NULL;


--
-- Name: org_roles deal_roles_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_roles
    ADD CONSTRAINT deal_roles_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: deal_stage_history deal_stage_history_deal_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_stage_history
    ADD CONSTRAINT deal_stage_history_deal_id_fkey FOREIGN KEY (deal_id) REFERENCES public.deals(id) ON DELETE CASCADE;


--
-- Name: deal_stage_history deal_stage_history_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_stage_history
    ADD CONSTRAINT deal_stage_history_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: deal_team_members deal_team_members_added_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_team_members
    ADD CONSTRAINT deal_team_members_added_by_fkey FOREIGN KEY (added_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: deal_team_members deal_team_members_deal_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_team_members
    ADD CONSTRAINT deal_team_members_deal_id_fkey FOREIGN KEY (deal_id) REFERENCES public.deals(id) ON DELETE CASCADE;


--
-- Name: deal_team_members deal_team_members_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_team_members
    ADD CONSTRAINT deal_team_members_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: deal_team_members deal_team_members_role_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_team_members
    ADD CONSTRAINT deal_team_members_role_id_fkey FOREIGN KEY (role_id) REFERENCES public.org_roles(id) ON DELETE SET NULL;


--
-- Name: deal_team_members deal_team_members_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_team_members
    ADD CONSTRAINT deal_team_members_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: deal_value_history deal_value_history_deal_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_value_history
    ADD CONSTRAINT deal_value_history_deal_id_fkey FOREIGN KEY (deal_id) REFERENCES public.deals(id) ON DELETE CASCADE;


--
-- Name: deal_value_history deal_value_history_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_value_history
    ADD CONSTRAINT deal_value_history_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: deals deals_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deals
    ADD CONSTRAINT deals_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;


--
-- Name: deals deals_economic_buyer_contact_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deals
    ADD CONSTRAINT deals_economic_buyer_contact_id_fkey FOREIGN KEY (economic_buyer_contact_id) REFERENCES public.contacts(id);


--
-- Name: deals deals_handover_playbook_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deals
    ADD CONSTRAINT deals_handover_playbook_id_fkey FOREIGN KEY (handover_playbook_id) REFERENCES public.playbooks(id) ON DELETE SET NULL;


--
-- Name: deals deals_owner_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deals
    ADD CONSTRAINT deals_owner_id_fkey FOREIGN KEY (owner_id) REFERENCES public.users(id);


--
-- Name: deals deals_playbook_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deals
    ADD CONSTRAINT deals_playbook_id_fkey FOREIGN KEY (playbook_id) REFERENCES public.playbooks(id) ON DELETE SET NULL;


--
-- Name: deals deals_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deals
    ADD CONSTRAINT deals_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: email_filter_log email_filter_log_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.email_filter_log
    ADD CONSTRAINT email_filter_log_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: email_filter_log email_filter_log_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.email_filter_log
    ADD CONSTRAINT email_filter_log_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: email_sync_history email_sync_history_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.email_sync_history
    ADD CONSTRAINT email_sync_history_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: email_threads email_threads_handover_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.email_threads
    ADD CONSTRAINT email_threads_handover_id_fkey FOREIGN KEY (handover_id) REFERENCES public.sales_handovers(id) ON DELETE CASCADE;


--
-- Name: email_threads email_threads_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.email_threads
    ADD CONSTRAINT email_threads_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: email_threads email_threads_tagged_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.email_threads
    ADD CONSTRAINT email_threads_tagged_by_fkey FOREIGN KEY (tagged_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: emails emails_contact_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.emails
    ADD CONSTRAINT emails_contact_id_fkey FOREIGN KEY (contact_id) REFERENCES public.contacts(id);


--
-- Name: emails emails_deal_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.emails
    ADD CONSTRAINT emails_deal_id_fkey FOREIGN KEY (deal_id) REFERENCES public.deals(id) ON DELETE CASCADE;


--
-- Name: emails emails_handover_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.emails
    ADD CONSTRAINT emails_handover_id_fkey FOREIGN KEY (handover_id) REFERENCES public.sales_handovers(id) ON DELETE SET NULL;


--
-- Name: emails emails_hidden_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.emails
    ADD CONSTRAINT emails_hidden_by_fkey FOREIGN KEY (hidden_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: emails emails_prospect_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.emails
    ADD CONSTRAINT emails_prospect_id_fkey FOREIGN KEY (prospect_id) REFERENCES public.prospects(id);


--
-- Name: emails emails_sender_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.emails
    ADD CONSTRAINT emails_sender_account_id_fkey FOREIGN KEY (sender_account_id) REFERENCES public.prospecting_sender_accounts(id) ON DELETE SET NULL;


--
-- Name: emails emails_tagged_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.emails
    ADD CONSTRAINT emails_tagged_by_fkey FOREIGN KEY (tagged_by) REFERENCES public.users(id);


--
-- Name: emails emails_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.emails
    ADD CONSTRAINT emails_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: enrichment_credit_log enrichment_credit_log_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.enrichment_credit_log
    ADD CONSTRAINT enrichment_credit_log_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE SET NULL;


--
-- Name: enrichment_credit_log enrichment_credit_log_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.enrichment_credit_log
    ADD CONSTRAINT enrichment_credit_log_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: enrichment_credit_log enrichment_credit_log_prospect_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.enrichment_credit_log
    ADD CONSTRAINT enrichment_credit_log_prospect_id_fkey FOREIGN KEY (prospect_id) REFERENCES public.prospects(id) ON DELETE SET NULL;


--
-- Name: entity_custom_fields entity_custom_fields_campaign_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.entity_custom_fields
    ADD CONSTRAINT entity_custom_fields_campaign_id_fkey FOREIGN KEY (campaign_id) REFERENCES public.prospecting_campaigns(id) ON DELETE CASCADE;


--
-- Name: entity_custom_fields entity_custom_fields_field_def_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.entity_custom_fields
    ADD CONSTRAINT entity_custom_fields_field_def_id_fkey FOREIGN KEY (field_def_id) REFERENCES public.custom_field_defs(id) ON DELETE SET NULL;


--
-- Name: entity_custom_fields entity_custom_fields_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.entity_custom_fields
    ADD CONSTRAINT entity_custom_fields_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: entity_signals entity_signals_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.entity_signals
    ADD CONSTRAINT entity_signals_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: entity_signals entity_signals_signal_def_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.entity_signals
    ADD CONSTRAINT entity_signals_signal_def_id_fkey FOREIGN KEY (signal_def_id) REFERENCES public.signal_defs(id) ON DELETE SET NULL;


--
-- Name: accounts fk_accounts_org; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT fk_accounts_org FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: action_config fk_action_config_org; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.action_config
    ADD CONSTRAINT fk_action_config_org FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: action_suggestions fk_action_suggestions_org; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.action_suggestions
    ADD CONSTRAINT fk_action_suggestions_org FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: actions fk_actions_account; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.actions
    ADD CONSTRAINT fk_actions_account FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE SET NULL;


--
-- Name: actions fk_actions_org; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.actions
    ADD CONSTRAINT fk_actions_org FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: ai_processing_log fk_ai_processing_log_org; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_processing_log
    ADD CONSTRAINT fk_ai_processing_log_org FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: calendar_sync_history fk_calendar_sync_history_org; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.calendar_sync_history
    ADD CONSTRAINT fk_calendar_sync_history_org FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: competitors fk_competitors_org; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.competitors
    ADD CONSTRAINT fk_competitors_org FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: contacts fk_contacts_org; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contacts
    ADD CONSTRAINT fk_contacts_org FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: deal_health_config fk_deal_health_config_org; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deal_health_config
    ADD CONSTRAINT fk_deal_health_config_org FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: deals fk_deals_org; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deals
    ADD CONSTRAINT fk_deals_org FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: daily_work_entries fk_dwen_account; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_entries
    ADD CONSTRAINT fk_dwen_account FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE SET NULL;


--
-- Name: daily_work_items fk_dwi_account; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_items
    ADD CONSTRAINT fk_dwi_account FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE SET NULL;


--
-- Name: daily_work_move_approvals fk_dwma_batch; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_approvals
    ADD CONSTRAINT fk_dwma_batch FOREIGN KEY (batch_id, request_id) REFERENCES public.daily_work_move_batches(id, request_id) ON DELETE CASCADE;


--
-- Name: daily_work_move_entries fk_dwme_batch; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.daily_work_move_entries
    ADD CONSTRAINT fk_dwme_batch FOREIGN KEY (batch_id, request_id) REFERENCES public.daily_work_move_batches(id, request_id) ON DELETE CASCADE;


--
-- Name: email_sync_history fk_email_sync_history_org; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.email_sync_history
    ADD CONSTRAINT fk_email_sync_history_org FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: emails fk_emails_org; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.emails
    ADD CONSTRAINT fk_emails_org FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: meeting_attendees fk_meeting_attendees_org_id; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meeting_attendees
    ADD CONSTRAINT fk_meeting_attendees_org_id FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: meeting_transcripts fk_meeting_transcripts_org; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meeting_transcripts
    ADD CONSTRAINT fk_meeting_transcripts_org FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: meetings fk_meetings_account_id; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meetings
    ADD CONSTRAINT fk_meetings_account_id FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE SET NULL;


--
-- Name: meetings fk_meetings_handover_id; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meetings
    ADD CONSTRAINT fk_meetings_handover_id FOREIGN KEY (handover_id) REFERENCES public.sales_handovers(id) ON DELETE SET NULL;


--
-- Name: meetings fk_meetings_org; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meetings
    ADD CONSTRAINT fk_meetings_org FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: meetings fk_meetings_prospect_id; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meetings
    ADD CONSTRAINT fk_meetings_prospect_id FOREIGN KEY (prospect_id) REFERENCES public.prospects(id) ON DELETE SET NULL;


--
-- Name: oauth_tokens fk_oauth_tokens_org; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oauth_tokens
    ADD CONSTRAINT fk_oauth_tokens_org FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: project_play_instances fk_ppi_added_by_move_request; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_instances
    ADD CONSTRAINT fk_ppi_added_by_move_request FOREIGN KEY (added_by_move_request_id) REFERENCES public.daily_work_move_requests(id) ON DELETE SET NULL;


--
-- Name: prompts fk_prompts_org; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prompts
    ADD CONSTRAINT fk_prompts_org FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: proposals fk_proposals_org; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.proposals
    ADD CONSTRAINT fk_proposals_org FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: sequence_step_logs fk_ssl_sender_account; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_step_logs
    ADD CONSTRAINT fk_ssl_sender_account FOREIGN KEY (sender_account_id) REFERENCES public.prospecting_sender_accounts(id) ON DELETE SET NULL;


--
-- Name: storage_files fk_storage_files_org; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.storage_files
    ADD CONSTRAINT fk_storage_files_org FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: user_module_access fk_uma_source_move_request; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_module_access
    ADD CONSTRAINT fk_uma_source_move_request FOREIGN KEY (source_move_request_id) REFERENCES public.daily_work_move_requests(id) ON DELETE SET NULL;


--
-- Name: user_prompts fk_user_prompts_org; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_prompts
    ADD CONSTRAINT fk_user_prompts_org FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: users fk_users_org; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT fk_users_org FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: holiday_calendar_dates holiday_calendar_dates_calendar_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holiday_calendar_dates
    ADD CONSTRAINT holiday_calendar_dates_calendar_id_fkey FOREIGN KEY (calendar_id) REFERENCES public.holiday_calendars(id) ON DELETE CASCADE;


--
-- Name: holiday_calendar_dates holiday_calendar_dates_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holiday_calendar_dates
    ADD CONSTRAINT holiday_calendar_dates_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: holiday_calendars holiday_calendars_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holiday_calendars
    ADD CONSTRAINT holiday_calendars_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: holiday_calendars holiday_calendars_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holiday_calendars
    ADD CONSTRAINT holiday_calendars_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: linkedin_profiles linkedin_profiles_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.linkedin_profiles
    ADD CONSTRAINT linkedin_profiles_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: list_signal_mappings list_signal_mappings_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.list_signal_mappings
    ADD CONSTRAINT list_signal_mappings_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: list_signal_mappings list_signal_mappings_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.list_signal_mappings
    ADD CONSTRAINT list_signal_mappings_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: meeting_attendees meeting_attendees_contact_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meeting_attendees
    ADD CONSTRAINT meeting_attendees_contact_id_fkey FOREIGN KEY (contact_id) REFERENCES public.contacts(id) ON DELETE CASCADE;


--
-- Name: meeting_attendees meeting_attendees_meeting_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meeting_attendees
    ADD CONSTRAINT meeting_attendees_meeting_id_fkey FOREIGN KEY (meeting_id) REFERENCES public.meetings(id) ON DELETE CASCADE;


--
-- Name: meeting_attendees meeting_attendees_prospect_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meeting_attendees
    ADD CONSTRAINT meeting_attendees_prospect_id_fkey FOREIGN KEY (prospect_id) REFERENCES public.prospects(id) ON DELETE SET NULL;


--
-- Name: meeting_transcripts meeting_transcripts_deal_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meeting_transcripts
    ADD CONSTRAINT meeting_transcripts_deal_id_fkey FOREIGN KEY (deal_id) REFERENCES public.deals(id) ON DELETE SET NULL;


--
-- Name: meeting_transcripts meeting_transcripts_meeting_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meeting_transcripts
    ADD CONSTRAINT meeting_transcripts_meeting_id_fkey FOREIGN KEY (meeting_id) REFERENCES public.meetings(id) ON DELETE CASCADE;


--
-- Name: meeting_transcripts meeting_transcripts_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meeting_transcripts
    ADD CONSTRAINT meeting_transcripts_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: meetings meetings_action_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meetings
    ADD CONSTRAINT meetings_action_id_fkey FOREIGN KEY (action_id) REFERENCES public.actions(id) ON DELETE SET NULL;


--
-- Name: meetings meetings_deal_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meetings
    ADD CONSTRAINT meetings_deal_id_fkey FOREIGN KEY (deal_id) REFERENCES public.deals(id) ON DELETE CASCADE;


--
-- Name: meetings meetings_transcript_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meetings
    ADD CONSTRAINT meetings_transcript_id_fkey FOREIGN KEY (transcript_id) REFERENCES public.meeting_transcripts(id);


--
-- Name: meetings meetings_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meetings
    ADD CONSTRAINT meetings_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: module_access_requests module_access_requests_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.module_access_requests
    ADD CONSTRAINT module_access_requests_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: module_access_requests module_access_requests_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.module_access_requests
    ADD CONSTRAINT module_access_requests_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: msteams_connections msteams_connections_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_connections
    ADD CONSTRAINT msteams_connections_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: msteams_connections msteams_connections_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_connections
    ADD CONSTRAINT msteams_connections_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: msteams_conversation_participants msteams_conversation_participants_conversation_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_conversation_participants
    ADD CONSTRAINT msteams_conversation_participants_conversation_id_fkey FOREIGN KEY (conversation_id) REFERENCES public.msteams_conversations(id) ON DELETE CASCADE;


--
-- Name: msteams_conversation_participants msteams_conversation_participants_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_conversation_participants
    ADD CONSTRAINT msteams_conversation_participants_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: msteams_conversation_participants msteams_conversation_participants_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_conversation_participants
    ADD CONSTRAINT msteams_conversation_participants_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: msteams_conversations msteams_conversations_bound_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_conversations
    ADD CONSTRAINT msteams_conversations_bound_by_fkey FOREIGN KEY (bound_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: msteams_conversations msteams_conversations_connection_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_conversations
    ADD CONSTRAINT msteams_conversations_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.msteams_connections(id) ON DELETE CASCADE;


--
-- Name: msteams_conversations msteams_conversations_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_conversations
    ADD CONSTRAINT msteams_conversations_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: msteams_conversations msteams_conversations_watched_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_conversations
    ADD CONSTRAINT msteams_conversations_watched_by_fkey FOREIGN KEY (watched_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: msteams_message_attachments msteams_message_attachments_message_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_message_attachments
    ADD CONSTRAINT msteams_message_attachments_message_id_fkey FOREIGN KEY (message_id) REFERENCES public.msteams_messages(id) ON DELETE CASCADE;


--
-- Name: msteams_message_attachments msteams_message_attachments_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_message_attachments
    ADD CONSTRAINT msteams_message_attachments_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: msteams_message_attachments msteams_message_attachments_removed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_message_attachments
    ADD CONSTRAINT msteams_message_attachments_removed_by_fkey FOREIGN KEY (removed_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: msteams_message_attachments msteams_message_attachments_storage_file_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_message_attachments
    ADD CONSTRAINT msteams_message_attachments_storage_file_id_fkey FOREIGN KEY (storage_file_id) REFERENCES public.storage_files(id) ON DELETE SET NULL;


--
-- Name: msteams_messages msteams_messages_conversation_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_messages
    ADD CONSTRAINT msteams_messages_conversation_id_fkey FOREIGN KEY (conversation_id) REFERENCES public.msteams_conversations(id) ON DELETE CASCADE;


--
-- Name: msteams_messages msteams_messages_excluded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_messages
    ADD CONSTRAINT msteams_messages_excluded_by_fkey FOREIGN KEY (excluded_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: msteams_messages msteams_messages_from_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_messages
    ADD CONSTRAINT msteams_messages_from_user_id_fkey FOREIGN KEY (from_user_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: msteams_messages msteams_messages_handover_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_messages
    ADD CONSTRAINT msteams_messages_handover_id_fkey FOREIGN KEY (handover_id) REFERENCES public.sales_handovers(id) ON DELETE SET NULL;


--
-- Name: msteams_messages msteams_messages_moved_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_messages
    ADD CONSTRAINT msteams_messages_moved_by_fkey FOREIGN KEY (moved_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: msteams_messages msteams_messages_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_messages
    ADD CONSTRAINT msteams_messages_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: msteams_messages msteams_messages_thread_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_messages
    ADD CONSTRAINT msteams_messages_thread_id_fkey FOREIGN KEY (thread_id) REFERENCES public.msteams_threads(id) ON DELETE CASCADE;


--
-- Name: msteams_subscriptions msteams_subscriptions_connection_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_subscriptions
    ADD CONSTRAINT msteams_subscriptions_connection_id_fkey FOREIGN KEY (connection_id) REFERENCES public.msteams_connections(id) ON DELETE CASCADE;


--
-- Name: msteams_subscriptions msteams_subscriptions_conversation_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_subscriptions
    ADD CONSTRAINT msteams_subscriptions_conversation_id_fkey FOREIGN KEY (conversation_id) REFERENCES public.msteams_conversations(id) ON DELETE CASCADE;


--
-- Name: msteams_subscriptions msteams_subscriptions_failed_over_from_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_subscriptions
    ADD CONSTRAINT msteams_subscriptions_failed_over_from_fkey FOREIGN KEY (failed_over_from) REFERENCES public.msteams_connections(id) ON DELETE SET NULL;


--
-- Name: msteams_subscriptions msteams_subscriptions_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_subscriptions
    ADD CONSTRAINT msteams_subscriptions_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: msteams_subscriptions msteams_subscriptions_owner_connection_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_subscriptions
    ADD CONSTRAINT msteams_subscriptions_owner_connection_id_fkey FOREIGN KEY (owner_connection_id) REFERENCES public.msteams_connections(id) ON DELETE SET NULL;


--
-- Name: msteams_threads msteams_threads_attributed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_threads
    ADD CONSTRAINT msteams_threads_attributed_by_fkey FOREIGN KEY (attributed_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: msteams_threads msteams_threads_conversation_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_threads
    ADD CONSTRAINT msteams_threads_conversation_id_fkey FOREIGN KEY (conversation_id) REFERENCES public.msteams_conversations(id) ON DELETE CASCADE;


--
-- Name: msteams_threads msteams_threads_handover_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_threads
    ADD CONSTRAINT msteams_threads_handover_id_fkey FOREIGN KEY (handover_id) REFERENCES public.sales_handovers(id) ON DELETE SET NULL;


--
-- Name: msteams_threads msteams_threads_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.msteams_threads
    ADD CONSTRAINT msteams_threads_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: notifications notifications_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications
    ADD CONSTRAINT notifications_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: notifications notifications_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications
    ADD CONSTRAINT notifications_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: oauth_tokens oauth_tokens_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oauth_tokens
    ADD CONSTRAINT oauth_tokens_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: org_action_config org_action_config_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_action_config
    ADD CONSTRAINT org_action_config_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: org_action_config org_action_config_updated_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_action_config
    ADD CONSTRAINT org_action_config_updated_by_fkey FOREIGN KEY (updated_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: org_email_domains org_email_domains_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_email_domains
    ADD CONSTRAINT org_email_domains_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: org_functions org_functions_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_functions
    ADD CONSTRAINT org_functions_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: org_functions org_functions_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_functions
    ADD CONSTRAINT org_functions_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: org_hierarchy org_hierarchy_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_hierarchy
    ADD CONSTRAINT org_hierarchy_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: org_hierarchy org_hierarchy_reports_to_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_hierarchy
    ADD CONSTRAINT org_hierarchy_reports_to_fkey FOREIGN KEY (reports_to) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: org_hierarchy org_hierarchy_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_hierarchy
    ADD CONSTRAINT org_hierarchy_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: org_integrations org_integrations_connected_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_integrations
    ADD CONSTRAINT org_integrations_connected_by_fkey FOREIGN KEY (connected_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: org_integrations org_integrations_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_integrations
    ADD CONSTRAINT org_integrations_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: org_invitations org_invitations_invited_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_invitations
    ADD CONSTRAINT org_invitations_invited_by_fkey FOREIGN KEY (invited_by) REFERENCES public.users(id);


--
-- Name: org_invitations org_invitations_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_invitations
    ADD CONSTRAINT org_invitations_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: org_invitations org_invitations_role_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_invitations
    ADD CONSTRAINT org_invitations_role_id_fkey FOREIGN KEY (role_id) REFERENCES public.org_roles(id) ON DELETE SET NULL;


--
-- Name: org_invites org_invites_invited_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_invites
    ADD CONSTRAINT org_invites_invited_by_fkey FOREIGN KEY (invited_by) REFERENCES public.users(id);


--
-- Name: org_invites org_invites_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_invites
    ADD CONSTRAINT org_invites_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: org_skill_installs org_skill_installs_bundle_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_skill_installs
    ADD CONSTRAINT org_skill_installs_bundle_id_fkey FOREIGN KEY (bundle_id) REFERENCES public.skill_bundles(id);


--
-- Name: org_skill_installs org_skill_installs_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_skill_installs
    ADD CONSTRAINT org_skill_installs_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: org_slack_installs org_slack_installs_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_slack_installs
    ADD CONSTRAINT org_slack_installs_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: org_storage_accounts org_storage_accounts_connected_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_storage_accounts
    ADD CONSTRAINT org_storage_accounts_connected_by_fkey FOREIGN KEY (connected_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: org_storage_accounts org_storage_accounts_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_storage_accounts
    ADD CONSTRAINT org_storage_accounts_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: org_twilio_accounts org_twilio_accounts_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_twilio_accounts
    ADD CONSTRAINT org_twilio_accounts_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: org_users org_users_invited_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_users
    ADD CONSTRAINT org_users_invited_by_fkey FOREIGN KEY (invited_by) REFERENCES public.users(id);


--
-- Name: org_users org_users_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_users
    ADD CONSTRAINT org_users_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: org_users org_users_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_users
    ADD CONSTRAINT org_users_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: org_whatsapp_accounts org_whatsapp_accounts_connected_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_whatsapp_accounts
    ADD CONSTRAINT org_whatsapp_accounts_connected_by_fkey FOREIGN KEY (connected_by) REFERENCES public.users(id);


--
-- Name: org_whatsapp_accounts org_whatsapp_accounts_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.org_whatsapp_accounts
    ADD CONSTRAINT org_whatsapp_accounts_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: organizations organizations_suspended_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.organizations
    ADD CONSTRAINT organizations_suspended_by_fkey FOREIGN KEY (suspended_by) REFERENCES public.users(id);


--
-- Name: password_reset_tokens password_reset_tokens_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.password_reset_tokens
    ADD CONSTRAINT password_reset_tokens_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: pipeline_stages pipeline_stages_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pipeline_stages
    ADD CONSTRAINT pipeline_stages_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: platform_settings platform_settings_updated_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.platform_settings
    ADD CONSTRAINT platform_settings_updated_by_fkey FOREIGN KEY (updated_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: play_due_date_revisions play_due_date_revisions_contract_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_due_date_revisions
    ADD CONSTRAINT play_due_date_revisions_contract_fkey FOREIGN KEY (contract_play_instance_id) REFERENCES public.contract_play_instances(id) ON DELETE CASCADE;


--
-- Name: play_due_date_revisions play_due_date_revisions_deal_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_due_date_revisions
    ADD CONSTRAINT play_due_date_revisions_deal_fkey FOREIGN KEY (deal_play_instance_id) REFERENCES public.deal_play_instances(id) ON DELETE CASCADE;


--
-- Name: play_due_date_revisions play_due_date_revisions_org_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_due_date_revisions
    ADD CONSTRAINT play_due_date_revisions_org_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: play_due_date_revisions play_due_date_revisions_project_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_due_date_revisions
    ADD CONSTRAINT play_due_date_revisions_project_fkey FOREIGN KEY (project_play_instance_id) REFERENCES public.project_play_instances(id) ON DELETE CASCADE;


--
-- Name: play_due_date_revisions play_due_date_revisions_user_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_due_date_revisions
    ADD CONSTRAINT play_due_date_revisions_user_fkey FOREIGN KEY (revised_by) REFERENCES public.users(id);


--
-- Name: play_evidence play_evidence_accepted_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_evidence
    ADD CONSTRAINT play_evidence_accepted_by_fkey FOREIGN KEY (accepted_by) REFERENCES public.users(id);


--
-- Name: play_evidence play_evidence_daily_work_entry_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_evidence
    ADD CONSTRAINT play_evidence_daily_work_entry_id_fkey FOREIGN KEY (daily_work_entry_id) REFERENCES public.daily_work_entries(id) ON DELETE CASCADE;


--
-- Name: play_evidence play_evidence_instance_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_evidence
    ADD CONSTRAINT play_evidence_instance_fkey FOREIGN KEY (project_play_instance_id) REFERENCES public.project_play_instances(id) ON DELETE CASCADE;


--
-- Name: CONSTRAINT play_evidence_instance_fkey ON play_evidence; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON CONSTRAINT play_evidence_instance_fkey ON public.play_evidence IS 'ON DELETE CASCADE, and now actually reachable (2026_121). Scoped to the deleted task: the same message accepted as evidence on another task is a separate row with a different project_play_instance_id and is not touched. The whatsapp_messages row is never affected — evidence is a citation, not the thing cited.';


--
-- Name: play_evidence play_evidence_message_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_evidence
    ADD CONSTRAINT play_evidence_message_fkey FOREIGN KEY (whatsapp_message_id) REFERENCES public.whatsapp_messages(id) ON DELETE SET NULL;


--
-- Name: play_evidence play_evidence_msteams_message_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_evidence
    ADD CONSTRAINT play_evidence_msteams_message_id_fkey FOREIGN KEY (msteams_message_id) REFERENCES public.msteams_messages(id) ON DELETE SET NULL;


--
-- Name: play_evidence play_evidence_org_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_evidence
    ADD CONSTRAINT play_evidence_org_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: play_evidence play_evidence_revoked_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_evidence
    ADD CONSTRAINT play_evidence_revoked_by_fkey FOREIGN KEY (revoked_by) REFERENCES public.users(id);


--
-- Name: play_evidence play_evidence_storage_file_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_evidence
    ADD CONSTRAINT play_evidence_storage_file_id_fkey FOREIGN KEY (storage_file_id) REFERENCES public.storage_files(id) ON DELETE SET NULL;


--
-- Name: play_note_attachments play_note_attachments_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_note_attachments
    ADD CONSTRAINT play_note_attachments_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: play_note_attachments play_note_attachments_play_note_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_note_attachments
    ADD CONSTRAINT play_note_attachments_play_note_id_fkey FOREIGN KEY (play_note_id) REFERENCES public.play_notes(id) ON DELETE CASCADE;


--
-- Name: play_note_attachments play_note_attachments_storage_file_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_note_attachments
    ADD CONSTRAINT play_note_attachments_storage_file_id_fkey FOREIGN KEY (storage_file_id) REFERENCES public.storage_files(id) ON DELETE SET NULL;


--
-- Name: play_note_attachments play_note_attachments_uploaded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_note_attachments
    ADD CONSTRAINT play_note_attachments_uploaded_by_fkey FOREIGN KEY (uploaded_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: play_notes play_notes_author_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_notes
    ADD CONSTRAINT play_notes_author_id_fkey FOREIGN KEY (author_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: play_notes play_notes_daily_work_entry_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_notes
    ADD CONSTRAINT play_notes_daily_work_entry_id_fkey FOREIGN KEY (daily_work_entry_id) REFERENCES public.daily_work_entries(id) ON DELETE CASCADE;


--
-- Name: play_notes play_notes_deleted_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_notes
    ADD CONSTRAINT play_notes_deleted_by_fkey FOREIGN KEY (deleted_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: play_notes play_notes_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_notes
    ADD CONSTRAINT play_notes_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: play_notes play_notes_project_play_instance_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.play_notes
    ADD CONSTRAINT play_notes_project_play_instance_id_fkey FOREIGN KEY (project_play_instance_id) REFERENCES public.project_play_instances(id) ON DELETE CASCADE;


--
-- Name: playbook_play_roles playbook_play_roles_play_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_play_roles
    ADD CONSTRAINT playbook_play_roles_play_id_fkey FOREIGN KEY (play_id) REFERENCES public.playbook_plays(id) ON DELETE CASCADE;


--
-- Name: playbook_play_roles playbook_play_roles_role_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_play_roles
    ADD CONSTRAINT playbook_play_roles_role_id_fkey FOREIGN KEY (role_id) REFERENCES public.org_roles(id) ON DELETE CASCADE;


--
-- Name: playbook_plays playbook_plays_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_plays
    ADD CONSTRAINT playbook_plays_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id);


--
-- Name: playbook_plays playbook_plays_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_plays
    ADD CONSTRAINT playbook_plays_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: playbook_plays playbook_plays_playbook_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_plays
    ADD CONSTRAINT playbook_plays_playbook_id_fkey FOREIGN KEY (playbook_id) REFERENCES public.playbooks(id) ON DELETE CASCADE;


--
-- Name: playbook_plays playbook_plays_role_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_plays
    ADD CONSTRAINT playbook_plays_role_id_fkey FOREIGN KEY (role_id) REFERENCES public.org_roles(id);


--
-- Name: playbook_plays playbook_plays_unlocks_play_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_plays
    ADD CONSTRAINT playbook_plays_unlocks_play_id_fkey FOREIGN KEY (unlocks_play_id) REFERENCES public.playbook_plays(id) ON DELETE SET NULL;


--
-- Name: playbook_registrations playbook_registrations_approved_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_registrations
    ADD CONSTRAINT playbook_registrations_approved_by_fkey FOREIGN KEY (approved_by) REFERENCES public.users(id);


--
-- Name: playbook_registrations playbook_registrations_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_registrations
    ADD CONSTRAINT playbook_registrations_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: playbook_registrations playbook_registrations_owner_team_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_registrations
    ADD CONSTRAINT playbook_registrations_owner_team_id_fkey FOREIGN KEY (owner_team_id) REFERENCES public.teams(id);


--
-- Name: playbook_registrations playbook_registrations_reviewer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_registrations
    ADD CONSTRAINT playbook_registrations_reviewer_id_fkey FOREIGN KEY (reviewer_id) REFERENCES public.users(id);


--
-- Name: playbook_registrations playbook_registrations_submitter_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_registrations
    ADD CONSTRAINT playbook_registrations_submitter_id_fkey FOREIGN KEY (submitter_id) REFERENCES public.users(id);


--
-- Name: playbook_roles playbook_roles_playbook_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_roles
    ADD CONSTRAINT playbook_roles_playbook_id_fkey FOREIGN KEY (playbook_id) REFERENCES public.playbooks(id) ON DELETE CASCADE;


--
-- Name: playbook_roles playbook_roles_role_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_roles
    ADD CONSTRAINT playbook_roles_role_id_fkey FOREIGN KEY (role_id) REFERENCES public.org_roles(id) ON DELETE CASCADE;


--
-- Name: playbook_stages playbook_stages_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_stages
    ADD CONSTRAINT playbook_stages_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: playbook_stages playbook_stages_playbook_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_stages
    ADD CONSTRAINT playbook_stages_playbook_id_fkey FOREIGN KEY (playbook_id) REFERENCES public.playbooks(id) ON DELETE CASCADE;


--
-- Name: playbook_teams playbook_teams_playbook_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_teams
    ADD CONSTRAINT playbook_teams_playbook_id_fkey FOREIGN KEY (playbook_id) REFERENCES public.playbooks(id) ON DELETE CASCADE;


--
-- Name: playbook_teams playbook_teams_team_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_teams
    ADD CONSTRAINT playbook_teams_team_id_fkey FOREIGN KEY (team_id) REFERENCES public.teams(id) ON DELETE CASCADE;


--
-- Name: playbook_user_access playbook_user_access_playbook_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_user_access
    ADD CONSTRAINT playbook_user_access_playbook_id_fkey FOREIGN KEY (playbook_id) REFERENCES public.playbooks(id) ON DELETE CASCADE;


--
-- Name: playbook_user_access playbook_user_access_set_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_user_access
    ADD CONSTRAINT playbook_user_access_set_by_fkey FOREIGN KEY (set_by) REFERENCES public.users(id);


--
-- Name: playbook_user_access playbook_user_access_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_user_access
    ADD CONSTRAINT playbook_user_access_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: playbook_versions playbook_versions_approved_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_versions
    ADD CONSTRAINT playbook_versions_approved_by_fkey FOREIGN KEY (approved_by) REFERENCES public.users(id);


--
-- Name: playbook_versions playbook_versions_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_versions
    ADD CONSTRAINT playbook_versions_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id);


--
-- Name: playbook_versions playbook_versions_playbook_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbook_versions
    ADD CONSTRAINT playbook_versions_playbook_id_fkey FOREIGN KEY (playbook_id) REFERENCES public.playbooks(id) ON DELETE CASCADE;


--
-- Name: playbooks playbooks_archived_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbooks
    ADD CONSTRAINT playbooks_archived_by_fkey FOREIGN KEY (archived_by) REFERENCES public.users(id);


--
-- Name: playbooks playbooks_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbooks
    ADD CONSTRAINT playbooks_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id);


--
-- Name: playbooks playbooks_current_version_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbooks
    ADD CONSTRAINT playbooks_current_version_id_fkey FOREIGN KEY (current_version_id) REFERENCES public.playbook_versions(id);


--
-- Name: playbooks playbooks_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbooks
    ADD CONSTRAINT playbooks_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: playbooks playbooks_replacement_pb_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.playbooks
    ADD CONSTRAINT playbooks_replacement_pb_id_fkey FOREIGN KEY (replacement_pb_id) REFERENCES public.playbooks(id);


--
-- Name: product_catalog product_catalog_group_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_catalog
    ADD CONSTRAINT product_catalog_group_id_fkey FOREIGN KEY (group_id) REFERENCES public.product_groups(id) ON DELETE SET NULL;


--
-- Name: product_catalog product_catalog_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_catalog
    ADD CONSTRAINT product_catalog_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: product_groups product_groups_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_groups
    ADD CONSTRAINT product_groups_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: product_groups product_groups_parent_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_groups
    ADD CONSTRAINT product_groups_parent_id_fkey FOREIGN KEY (parent_id) REFERENCES public.product_groups(id) ON DELETE CASCADE;


--
-- Name: project_contacts project_contacts_contact_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_contacts
    ADD CONSTRAINT project_contacts_contact_id_fkey FOREIGN KEY (contact_id) REFERENCES public.contacts(id) ON DELETE CASCADE;


--
-- Name: project_contacts project_contacts_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_contacts
    ADD CONSTRAINT project_contacts_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: project_folders project_folders_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_folders
    ADD CONSTRAINT project_folders_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: project_folders project_folders_handover_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_folders
    ADD CONSTRAINT project_folders_handover_id_fkey FOREIGN KEY (handover_id) REFERENCES public.sales_handovers(id) ON DELETE CASCADE;


--
-- Name: project_folders project_folders_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_folders
    ADD CONSTRAINT project_folders_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: project_members project_members_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_members
    ADD CONSTRAINT project_members_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: project_members project_members_role_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_members
    ADD CONSTRAINT project_members_role_id_fkey FOREIGN KEY (role_id) REFERENCES public.org_roles(id) ON DELETE SET NULL;


--
-- Name: project_members project_members_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_members
    ADD CONSTRAINT project_members_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: project_play_assignees project_play_assignees_assigned_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_assignees
    ADD CONSTRAINT project_play_assignees_assigned_by_fkey FOREIGN KEY (assigned_by) REFERENCES public.users(id);


--
-- Name: project_play_assignees project_play_assignees_instance_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_assignees
    ADD CONSTRAINT project_play_assignees_instance_id_fkey FOREIGN KEY (instance_id) REFERENCES public.project_play_instances(id) ON DELETE CASCADE;


--
-- Name: project_play_assignees project_play_assignees_role_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_assignees
    ADD CONSTRAINT project_play_assignees_role_id_fkey FOREIGN KEY (role_id) REFERENCES public.org_roles(id) ON DELETE SET NULL;


--
-- Name: project_play_assignees project_play_assignees_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_assignees
    ADD CONSTRAINT project_play_assignees_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: project_play_instances project_play_instances_action_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_instances
    ADD CONSTRAINT project_play_instances_action_id_fkey FOREIGN KEY (action_id) REFERENCES public.actions(id) ON DELETE SET NULL;


--
-- Name: project_play_instances project_play_instances_completed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_instances
    ADD CONSTRAINT project_play_instances_completed_by_fkey FOREIGN KEY (completed_by) REFERENCES public.users(id);


--
-- Name: project_play_instances project_play_instances_handover_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_instances
    ADD CONSTRAINT project_play_instances_handover_fkey FOREIGN KEY (handover_id) REFERENCES public.sales_handovers(id) ON DELETE CASCADE;


--
-- Name: project_play_instances project_play_instances_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_instances
    ADD CONSTRAINT project_play_instances_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: project_play_instances project_play_instances_overridden_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_instances
    ADD CONSTRAINT project_play_instances_overridden_by_fkey FOREIGN KEY (overridden_by) REFERENCES public.users(id);


--
-- Name: project_play_instances project_play_instances_owner_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_instances
    ADD CONSTRAINT project_play_instances_owner_user_id_fkey FOREIGN KEY (owner_user_id) REFERENCES public.users(id);


--
-- Name: project_play_instances project_play_instances_parent_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_instances
    ADD CONSTRAINT project_play_instances_parent_fkey FOREIGN KEY (parent_instance_id) REFERENCES public.project_play_instances(id) ON DELETE CASCADE;


--
-- Name: project_play_instances project_play_instances_play_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_instances
    ADD CONSTRAINT project_play_instances_play_id_fkey FOREIGN KEY (play_id) REFERENCES public.playbook_plays(id) ON DELETE RESTRICT;


--
-- Name: project_play_instances project_play_instances_playbook_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_instances
    ADD CONSTRAINT project_play_instances_playbook_id_fkey FOREIGN KEY (playbook_id) REFERENCES public.playbooks(id) ON DELETE SET NULL;


--
-- Name: project_play_instances project_play_instances_review_submitted_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_instances
    ADD CONSTRAINT project_play_instances_review_submitted_by_fkey FOREIGN KEY (review_submitted_by) REFERENCES public.users(id);


--
-- Name: project_play_status_transitions project_play_status_transitions_actor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_status_transitions
    ADD CONSTRAINT project_play_status_transitions_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: project_play_status_transitions project_play_status_transitions_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_status_transitions
    ADD CONSTRAINT project_play_status_transitions_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: project_play_status_transitions project_play_status_transitions_project_play_instance_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_status_transitions
    ADD CONSTRAINT project_play_status_transitions_project_play_instance_id_fkey FOREIGN KEY (project_play_instance_id) REFERENCES public.project_play_instances(id) ON DELETE CASCADE;


--
-- Name: project_play_watchers project_play_watchers_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_watchers
    ADD CONSTRAINT project_play_watchers_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: project_play_watchers project_play_watchers_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_watchers
    ADD CONSTRAINT project_play_watchers_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: project_play_watchers project_play_watchers_play_instance_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_watchers
    ADD CONSTRAINT project_play_watchers_play_instance_fkey FOREIGN KEY (play_instance_id) REFERENCES public.project_play_instances(id) ON DELETE CASCADE;


--
-- Name: project_play_watchers project_play_watchers_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_play_watchers
    ADD CONSTRAINT project_play_watchers_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: project_stages project_stages_handover_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project_stages
    ADD CONSTRAINT project_stages_handover_id_fkey FOREIGN KEY (handover_id) REFERENCES public.sales_handovers(id) ON DELETE CASCADE;


--
-- Name: prompts prompts_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prompts
    ADD CONSTRAINT prompts_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: proposals proposals_deal_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.proposals
    ADD CONSTRAINT proposals_deal_id_fkey FOREIGN KEY (deal_id) REFERENCES public.deals(id) ON DELETE CASCADE;


--
-- Name: proposals proposals_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.proposals
    ADD CONSTRAINT proposals_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: prospect_phones prospect_phones_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospect_phones
    ADD CONSTRAINT prospect_phones_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: prospect_phones prospect_phones_prospect_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospect_phones
    ADD CONSTRAINT prospect_phones_prospect_id_fkey FOREIGN KEY (prospect_id) REFERENCES public.prospects(id) ON DELETE CASCADE;


--
-- Name: prospecting_actions prospecting_actions_completed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_actions
    ADD CONSTRAINT prospecting_actions_completed_by_fkey FOREIGN KEY (completed_by) REFERENCES public.users(id);


--
-- Name: prospecting_actions prospecting_actions_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_actions
    ADD CONSTRAINT prospecting_actions_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: prospecting_actions prospecting_actions_play_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_actions
    ADD CONSTRAINT prospecting_actions_play_id_fkey FOREIGN KEY (play_id) REFERENCES public.playbook_plays(id) ON DELETE SET NULL;


--
-- Name: CONSTRAINT prospecting_actions_play_id_fkey ON prospecting_actions; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON CONSTRAINT prospecting_actions_play_id_fkey ON public.prospecting_actions IS 'Deliberately ON DELETE SET NULL, unlike the other playbook_plays references which are RESTRICT as of 2026_72. Per D19 prospecting is volume-asymmetric (thousands vs tens) and is not the lineage surface playbook versioning or Phase D extraction reads. RESTRICT here would let one historical prospecting action block a play permanently.';


--
-- Name: prospecting_actions prospecting_actions_playbook_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_actions
    ADD CONSTRAINT prospecting_actions_playbook_id_fkey FOREIGN KEY (playbook_id) REFERENCES public.playbooks(id) ON DELETE SET NULL;


--
-- Name: prospecting_actions prospecting_actions_prospect_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_actions
    ADD CONSTRAINT prospecting_actions_prospect_id_fkey FOREIGN KEY (prospect_id) REFERENCES public.prospects(id) ON DELETE CASCADE;


--
-- Name: prospecting_actions prospecting_actions_strap_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_actions
    ADD CONSTRAINT prospecting_actions_strap_id_fkey FOREIGN KEY (strap_id) REFERENCES public.straps(id);


--
-- Name: prospecting_actions prospecting_actions_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_actions
    ADD CONSTRAINT prospecting_actions_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: prospecting_activities prospecting_activities_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_activities
    ADD CONSTRAINT prospecting_activities_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: prospecting_activities prospecting_activities_prospect_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_activities
    ADD CONSTRAINT prospecting_activities_prospect_id_fkey FOREIGN KEY (prospect_id) REFERENCES public.prospects(id) ON DELETE CASCADE;


--
-- Name: prospecting_activities prospecting_activities_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_activities
    ADD CONSTRAINT prospecting_activities_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: prospecting_campaigns prospecting_campaigns_client_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_campaigns
    ADD CONSTRAINT prospecting_campaigns_client_id_fkey FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE SET NULL;


--
-- Name: prospecting_campaigns prospecting_campaigns_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_campaigns
    ADD CONSTRAINT prospecting_campaigns_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: prospecting_campaigns prospecting_campaigns_default_sequence_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_campaigns
    ADD CONSTRAINT prospecting_campaigns_default_sequence_id_fkey FOREIGN KEY (default_sequence_id) REFERENCES public.sequences(id) ON DELETE SET NULL;


--
-- Name: prospecting_campaigns prospecting_campaigns_delete_locked_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_campaigns
    ADD CONSTRAINT prospecting_campaigns_delete_locked_by_fkey FOREIGN KEY (delete_locked_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: prospecting_campaigns prospecting_campaigns_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_campaigns
    ADD CONSTRAINT prospecting_campaigns_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: prospecting_campaigns prospecting_campaigns_owner_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_campaigns
    ADD CONSTRAINT prospecting_campaigns_owner_id_fkey FOREIGN KEY (owner_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: prospecting_campaigns prospecting_campaigns_playbook_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_campaigns
    ADD CONSTRAINT prospecting_campaigns_playbook_id_fkey FOREIGN KEY (playbook_id) REFERENCES public.playbooks(id) ON DELETE SET NULL;


--
-- Name: prospecting_sender_accounts prospecting_sender_accounts_client_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_sender_accounts
    ADD CONSTRAINT prospecting_sender_accounts_client_id_fkey FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE CASCADE;


--
-- Name: prospecting_sender_accounts prospecting_sender_accounts_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_sender_accounts
    ADD CONSTRAINT prospecting_sender_accounts_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: prospecting_sender_accounts prospecting_sender_accounts_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospecting_sender_accounts
    ADD CONSTRAINT prospecting_sender_accounts_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: prospects prospects_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospects
    ADD CONSTRAINT prospects_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id);


--
-- Name: prospects prospects_campaign_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospects
    ADD CONSTRAINT prospects_campaign_id_fkey FOREIGN KEY (campaign_id) REFERENCES public.prospecting_campaigns(id) ON DELETE SET NULL;


--
-- Name: prospects prospects_client_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospects
    ADD CONSTRAINT prospects_client_id_fkey FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE SET NULL;


--
-- Name: prospects prospects_contact_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospects
    ADD CONSTRAINT prospects_contact_id_fkey FOREIGN KEY (contact_id) REFERENCES public.contacts(id);


--
-- Name: prospects prospects_deal_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospects
    ADD CONSTRAINT prospects_deal_id_fkey FOREIGN KEY (deal_id) REFERENCES public.deals(id);


--
-- Name: prospects prospects_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospects
    ADD CONSTRAINT prospects_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: prospects prospects_owner_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospects
    ADD CONSTRAINT prospects_owner_id_fkey FOREIGN KEY (owner_id) REFERENCES public.users(id);


--
-- Name: prospects prospects_playbook_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospects
    ADD CONSTRAINT prospects_playbook_id_fkey FOREIGN KEY (playbook_id) REFERENCES public.playbooks(id);


--
-- Name: prospects prospects_research_flagged_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospects
    ADD CONSTRAINT prospects_research_flagged_by_fkey FOREIGN KEY (research_flagged_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: prospects prospects_research_reviewed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prospects
    ADD CONSTRAINT prospects_research_reviewed_by_fkey FOREIGN KEY (research_reviewed_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: rule_violations rule_violations_execution_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rule_violations
    ADD CONSTRAINT rule_violations_execution_id_fkey FOREIGN KEY (execution_id) REFERENCES public.workflow_executions(id) ON DELETE SET NULL;


--
-- Name: rule_violations rule_violations_rule_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rule_violations
    ADD CONSTRAINT rule_violations_rule_id_fkey FOREIGN KEY (rule_id) REFERENCES public.workflow_rules(id) ON DELETE CASCADE;


--
-- Name: sales_handover_commitment_events sales_handover_commitment_events_commitment_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handover_commitment_events
    ADD CONSTRAINT sales_handover_commitment_events_commitment_id_fkey FOREIGN KEY (commitment_id) REFERENCES public.sales_handover_commitments(id) ON DELETE CASCADE;


--
-- Name: sales_handover_commitment_events sales_handover_commitment_events_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handover_commitment_events
    ADD CONSTRAINT sales_handover_commitment_events_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: sales_handover_commitment_events sales_handover_commitment_events_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handover_commitment_events
    ADD CONSTRAINT sales_handover_commitment_events_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: sales_handover_commitments sales_handover_commitments_closed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handover_commitments
    ADD CONSTRAINT sales_handover_commitments_closed_by_fkey FOREIGN KEY (closed_by) REFERENCES public.users(id);


--
-- Name: sales_handover_commitments sales_handover_commitments_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handover_commitments
    ADD CONSTRAINT sales_handover_commitments_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: sales_handover_commitments sales_handover_commitments_handover_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handover_commitments
    ADD CONSTRAINT sales_handover_commitments_handover_id_fkey FOREIGN KEY (handover_id) REFERENCES public.sales_handovers(id) ON DELETE CASCADE;


--
-- Name: sales_handover_commitments sales_handover_commitments_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handover_commitments
    ADD CONSTRAINT sales_handover_commitments_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: sales_handover_commitments sales_handover_commitments_owner_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handover_commitments
    ADD CONSTRAINT sales_handover_commitments_owner_user_id_fkey FOREIGN KEY (owner_user_id) REFERENCES public.users(id);


--
-- Name: sales_handover_plays sales_handover_plays_handover_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handover_plays
    ADD CONSTRAINT sales_handover_plays_handover_id_fkey FOREIGN KEY (handover_id) REFERENCES public.sales_handovers(id) ON DELETE CASCADE;


--
-- Name: sales_handover_plays sales_handover_plays_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handover_plays
    ADD CONSTRAINT sales_handover_plays_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: sales_handover_plays sales_handover_plays_play_instance_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handover_plays
    ADD CONSTRAINT sales_handover_plays_play_instance_id_fkey FOREIGN KEY (play_instance_id) REFERENCES public.deal_play_instances(id) ON DELETE CASCADE;


--
-- Name: sales_handovers sales_handovers_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handovers
    ADD CONSTRAINT sales_handovers_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE RESTRICT;


--
-- Name: sales_handovers sales_handovers_assigned_service_owner_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handovers
    ADD CONSTRAINT sales_handovers_assigned_service_owner_id_fkey FOREIGN KEY (assigned_service_owner_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: sales_handovers sales_handovers_cancelled_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handovers
    ADD CONSTRAINT sales_handovers_cancelled_by_fkey FOREIGN KEY (cancelled_by) REFERENCES public.users(id);


--
-- Name: sales_handovers sales_handovers_completed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handovers
    ADD CONSTRAINT sales_handovers_completed_by_fkey FOREIGN KEY (completed_by) REFERENCES public.users(id);


--
-- Name: sales_handovers sales_handovers_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handovers
    ADD CONSTRAINT sales_handovers_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE RESTRICT;


--
-- Name: sales_handovers sales_handovers_deal_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handovers
    ADD CONSTRAINT sales_handovers_deal_id_fkey FOREIGN KEY (deal_id) REFERENCES public.deals(id) ON DELETE CASCADE;


--
-- Name: sales_handovers sales_handovers_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handovers
    ADD CONSTRAINT sales_handovers_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: sales_handovers sales_handovers_playbook_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handovers
    ADD CONSTRAINT sales_handovers_playbook_id_fkey FOREIGN KEY (playbook_id) REFERENCES public.playbooks(id) ON DELETE SET NULL;


--
-- Name: sales_handovers sales_handovers_retired_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handovers
    ADD CONSTRAINT sales_handovers_retired_by_fkey FOREIGN KEY (retired_by) REFERENCES public.users(id);


--
-- Name: sales_handovers sales_handovers_signed_off_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales_handovers
    ADD CONSTRAINT sales_handovers_signed_off_by_fkey FOREIGN KEY (signed_off_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: sequence_enrollments sequence_enrollments_current_step_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_enrollments
    ADD CONSTRAINT sequence_enrollments_current_step_id_fkey FOREIGN KEY (current_step_id) REFERENCES public.sequence_steps(id) ON DELETE SET NULL;


--
-- Name: sequence_enrollments sequence_enrollments_experiment_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_enrollments
    ADD CONSTRAINT sequence_enrollments_experiment_id_fkey FOREIGN KEY (experiment_id) REFERENCES public.sequence_experiments(id) ON DELETE SET NULL;


--
-- Name: sequence_enrollments sequence_enrollments_sequence_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_enrollments
    ADD CONSTRAINT sequence_enrollments_sequence_id_fkey FOREIGN KEY (sequence_id) REFERENCES public.sequences(id) ON DELETE RESTRICT;


--
-- Name: sequence_experiments sequence_experiments_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_experiments
    ADD CONSTRAINT sequence_experiments_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: sequence_experiments sequence_experiments_sequence_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_experiments
    ADD CONSTRAINT sequence_experiments_sequence_id_fkey FOREIGN KEY (sequence_id) REFERENCES public.sequences(id) ON DELETE CASCADE;


--
-- Name: sequence_step_logs sequence_step_logs_enrollment_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_step_logs
    ADD CONSTRAINT sequence_step_logs_enrollment_id_fkey FOREIGN KEY (enrollment_id) REFERENCES public.sequence_enrollments(id) ON DELETE CASCADE;


--
-- Name: sequence_step_logs sequence_step_logs_sequence_step_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_step_logs
    ADD CONSTRAINT sequence_step_logs_sequence_step_id_fkey FOREIGN KEY (sequence_step_id) REFERENCES public.sequence_steps(id) ON DELETE RESTRICT;


--
-- Name: sequence_step_variants sequence_step_variants_experiment_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_step_variants
    ADD CONSTRAINT sequence_step_variants_experiment_id_fkey FOREIGN KEY (experiment_id) REFERENCES public.sequence_experiments(id) ON DELETE CASCADE;


--
-- Name: sequence_step_variants sequence_step_variants_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_step_variants
    ADD CONSTRAINT sequence_step_variants_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: sequence_step_variants sequence_step_variants_sequence_step_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_step_variants
    ADD CONSTRAINT sequence_step_variants_sequence_step_id_fkey FOREIGN KEY (sequence_step_id) REFERENCES public.sequence_steps(id) ON DELETE CASCADE;


--
-- Name: sequence_steps sequence_steps_sequence_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequence_steps
    ADD CONSTRAINT sequence_steps_sequence_id_fkey FOREIGN KEY (sequence_id) REFERENCES public.sequences(id) ON DELETE CASCADE;


--
-- Name: sequences sequences_client_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sequences
    ADD CONSTRAINT sequences_client_id_fkey FOREIGN KEY (client_id) REFERENCES public.clients(id) ON DELETE SET NULL;


--
-- Name: sf_activity_log sf_activity_log_gw_action_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sf_activity_log
    ADD CONSTRAINT sf_activity_log_gw_action_id_fkey FOREIGN KEY (gw_action_id) REFERENCES public.actions(id) ON DELETE SET NULL;


--
-- Name: sf_activity_log sf_activity_log_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sf_activity_log
    ADD CONSTRAINT sf_activity_log_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: signal_defs signal_defs_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.signal_defs
    ADD CONSTRAINT signal_defs_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: signal_defs signal_defs_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.signal_defs
    ADD CONSTRAINT signal_defs_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: skill_bundles skill_bundles_owner_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.skill_bundles
    ADD CONSTRAINT skill_bundles_owner_org_id_fkey FOREIGN KEY (owner_org_id) REFERENCES public.organizations(id);


--
-- Name: skill_runs skill_runs_bundle_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.skill_runs
    ADD CONSTRAINT skill_runs_bundle_id_fkey FOREIGN KEY (bundle_id) REFERENCES public.skill_bundles(id);


--
-- Name: skill_runs skill_runs_prompt_hash_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.skill_runs
    ADD CONSTRAINT skill_runs_prompt_hash_fkey FOREIGN KEY (prompt_hash) REFERENCES public.skill_prompt_versions(hash) ON DELETE SET NULL;


--
-- Name: sla_tiers sla_tiers_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sla_tiers
    ADD CONSTRAINT sla_tiers_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: storage_files storage_files_contact_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.storage_files
    ADD CONSTRAINT storage_files_contact_id_fkey FOREIGN KEY (contact_id) REFERENCES public.contacts(id) ON DELETE SET NULL;


--
-- Name: storage_files storage_files_deal_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.storage_files
    ADD CONSTRAINT storage_files_deal_id_fkey FOREIGN KEY (deal_id) REFERENCES public.deals(id) ON DELETE SET NULL;


--
-- Name: storage_files storage_files_handover_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.storage_files
    ADD CONSTRAINT storage_files_handover_id_fkey FOREIGN KEY (handover_id) REFERENCES public.sales_handovers(id) ON DELETE SET NULL;


--
-- Name: storage_files storage_files_hidden_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.storage_files
    ADD CONSTRAINT storage_files_hidden_by_fkey FOREIGN KEY (hidden_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: storage_files storage_files_tagged_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.storage_files
    ADD CONSTRAINT storage_files_tagged_by_fkey FOREIGN KEY (tagged_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: storage_files storage_files_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.storage_files
    ADD CONSTRAINT storage_files_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: strap_actions strap_actions_strap_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.strap_actions
    ADD CONSTRAINT strap_actions_strap_id_fkey FOREIGN KEY (strap_id) REFERENCES public.straps(id) ON DELETE CASCADE;


--
-- Name: straps straps_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.straps
    ADD CONSTRAINT straps_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id);


--
-- Name: straps straps_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.straps
    ADD CONSTRAINT straps_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id);


--
-- Name: straps straps_override_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.straps
    ADD CONSTRAINT straps_override_by_fkey FOREIGN KEY (override_by) REFERENCES public.users(id);


--
-- Name: straps straps_resolved_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.straps
    ADD CONSTRAINT straps_resolved_by_fkey FOREIGN KEY (resolved_by) REFERENCES public.users(id);


--
-- Name: super_admin_audit_log super_admin_audit_log_super_admin_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.super_admin_audit_log
    ADD CONSTRAINT super_admin_audit_log_super_admin_id_fkey FOREIGN KEY (super_admin_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: super_admins super_admins_granted_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.super_admins
    ADD CONSTRAINT super_admins_granted_by_fkey FOREIGN KEY (granted_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: super_admins super_admins_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.super_admins
    ADD CONSTRAINT super_admins_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: target_profiles target_profiles_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.target_profiles
    ADD CONSTRAINT target_profiles_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: target_profiles target_profiles_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.target_profiles
    ADD CONSTRAINT target_profiles_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: team_dimensions team_dimensions_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.team_dimensions
    ADD CONSTRAINT team_dimensions_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: team_memberships team_memberships_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.team_memberships
    ADD CONSTRAINT team_memberships_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: team_memberships team_memberships_team_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.team_memberships
    ADD CONSTRAINT team_memberships_team_id_fkey FOREIGN KEY (team_id) REFERENCES public.teams(id) ON DELETE CASCADE;


--
-- Name: team_memberships team_memberships_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.team_memberships
    ADD CONSTRAINT team_memberships_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: teams teams_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teams
    ADD CONSTRAINT teams_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: teams teams_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teams
    ADD CONSTRAINT teams_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: teams teams_parent_team_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teams
    ADD CONSTRAINT teams_parent_team_id_fkey FOREIGN KEY (parent_team_id) REFERENCES public.teams(id) ON DELETE SET NULL;


--
-- Name: user_module_access user_module_access_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_module_access
    ADD CONSTRAINT user_module_access_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: user_module_access user_module_access_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_module_access
    ADD CONSTRAINT user_module_access_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: user_preferences user_preferences_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_preferences
    ADD CONSTRAINT user_preferences_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: user_preferences user_preferences_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_preferences
    ADD CONSTRAINT user_preferences_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: user_prompts user_prompts_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_prompts
    ADD CONSTRAINT user_prompts_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: users users_whatsapp_phone_set_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_whatsapp_phone_set_by_fkey FOREIGN KEY (whatsapp_phone_set_by) REFERENCES public.users(id);


--
-- Name: whatsapp_capture_requests whatsapp_capture_requests_decided_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_capture_requests
    ADD CONSTRAINT whatsapp_capture_requests_decided_by_fkey FOREIGN KEY (decided_by) REFERENCES public.users(id);


--
-- Name: whatsapp_capture_requests whatsapp_capture_requests_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_capture_requests
    ADD CONSTRAINT whatsapp_capture_requests_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: whatsapp_capture_requests whatsapp_capture_requests_requested_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_capture_requests
    ADD CONSTRAINT whatsapp_capture_requests_requested_by_fkey FOREIGN KEY (requested_by) REFERENCES public.users(id);


--
-- Name: whatsapp_capture_requests whatsapp_capture_requests_session_group_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_capture_requests
    ADD CONSTRAINT whatsapp_capture_requests_session_group_id_fkey FOREIGN KEY (session_group_id) REFERENCES public.whatsapp_session_groups(id) ON DELETE CASCADE;


--
-- Name: whatsapp_capture_requests whatsapp_capture_requests_suggested_handover_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_capture_requests
    ADD CONSTRAINT whatsapp_capture_requests_suggested_handover_id_fkey FOREIGN KEY (suggested_handover_id) REFERENCES public.sales_handovers(id) ON DELETE SET NULL;


--
-- Name: whatsapp_messages whatsapp_messages_excluded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_messages
    ADD CONSTRAINT whatsapp_messages_excluded_by_fkey FOREIGN KEY (excluded_by) REFERENCES public.users(id);


--
-- Name: whatsapp_messages whatsapp_messages_handover_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_messages
    ADD CONSTRAINT whatsapp_messages_handover_id_fkey FOREIGN KEY (handover_id) REFERENCES public.sales_handovers(id) ON DELETE SET NULL;


--
-- Name: whatsapp_messages whatsapp_messages_handover_tagged_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_messages
    ADD CONSTRAINT whatsapp_messages_handover_tagged_by_fkey FOREIGN KEY (handover_tagged_by) REFERENCES public.users(id);


--
-- Name: whatsapp_messages whatsapp_messages_media_removed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_messages
    ADD CONSTRAINT whatsapp_messages_media_removed_by_fkey FOREIGN KEY (media_removed_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: whatsapp_messages whatsapp_messages_media_reviewed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_messages
    ADD CONSTRAINT whatsapp_messages_media_reviewed_by_fkey FOREIGN KEY (media_reviewed_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: whatsapp_messages whatsapp_messages_sent_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_messages
    ADD CONSTRAINT whatsapp_messages_sent_by_user_id_fkey FOREIGN KEY (sent_by_user_id) REFERENCES public.users(id);


--
-- Name: whatsapp_messages whatsapp_messages_storage_file_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_messages
    ADD CONSTRAINT whatsapp_messages_storage_file_id_fkey FOREIGN KEY (storage_file_id) REFERENCES public.storage_files(id) ON DELETE SET NULL;


--
-- Name: whatsapp_messages whatsapp_messages_template_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_messages
    ADD CONSTRAINT whatsapp_messages_template_id_fkey FOREIGN KEY (template_id) REFERENCES public.whatsapp_templates(id);


--
-- Name: whatsapp_messages whatsapp_messages_thread_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_messages
    ADD CONSTRAINT whatsapp_messages_thread_id_fkey FOREIGN KEY (thread_id) REFERENCES public.whatsapp_threads(id) ON DELETE CASCADE;


--
-- Name: whatsapp_session_auth whatsapp_session_auth_session_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_session_auth
    ADD CONSTRAINT whatsapp_session_auth_session_id_fkey FOREIGN KEY (session_id) REFERENCES public.whatsapp_sessions(id) ON DELETE CASCADE;


--
-- Name: whatsapp_session_group_members whatsapp_session_group_members_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_session_group_members
    ADD CONSTRAINT whatsapp_session_group_members_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: whatsapp_session_group_members whatsapp_session_group_members_session_group_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_session_group_members
    ADD CONSTRAINT whatsapp_session_group_members_session_group_id_fkey FOREIGN KEY (session_group_id) REFERENCES public.whatsapp_session_groups(id) ON DELETE CASCADE;


--
-- Name: whatsapp_session_group_members whatsapp_session_group_members_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_session_group_members
    ADD CONSTRAINT whatsapp_session_group_members_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: whatsapp_session_groups whatsapp_session_groups_bound_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_session_groups
    ADD CONSTRAINT whatsapp_session_groups_bound_by_fkey FOREIGN KEY (bound_by) REFERENCES public.users(id);


--
-- Name: whatsapp_session_groups whatsapp_session_groups_media_policy_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_session_groups
    ADD CONSTRAINT whatsapp_session_groups_media_policy_by_fkey FOREIGN KEY (media_policy_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: whatsapp_session_groups whatsapp_session_groups_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_session_groups
    ADD CONSTRAINT whatsapp_session_groups_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: whatsapp_session_groups whatsapp_session_groups_session_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_session_groups
    ADD CONSTRAINT whatsapp_session_groups_session_id_fkey FOREIGN KEY (session_id) REFERENCES public.whatsapp_sessions(id) ON DELETE CASCADE;


--
-- Name: whatsapp_session_groups whatsapp_session_groups_thread_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_session_groups
    ADD CONSTRAINT whatsapp_session_groups_thread_id_fkey FOREIGN KEY (thread_id) REFERENCES public.whatsapp_threads(id) ON DELETE SET NULL;


--
-- Name: whatsapp_session_groups whatsapp_session_groups_watched_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_session_groups
    ADD CONSTRAINT whatsapp_session_groups_watched_by_fkey FOREIGN KEY (watched_by) REFERENCES public.users(id);


--
-- Name: whatsapp_sessions whatsapp_sessions_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_sessions
    ADD CONSTRAINT whatsapp_sessions_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id);


--
-- Name: whatsapp_sessions whatsapp_sessions_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_sessions
    ADD CONSTRAINT whatsapp_sessions_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: whatsapp_sessions whatsapp_sessions_phone_confirmed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_sessions
    ADD CONSTRAINT whatsapp_sessions_phone_confirmed_by_fkey FOREIGN KEY (phone_confirmed_by) REFERENCES public.users(id);


--
-- Name: whatsapp_template_grants whatsapp_template_grants_template_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_template_grants
    ADD CONSTRAINT whatsapp_template_grants_template_id_fkey FOREIGN KEY (template_id) REFERENCES public.whatsapp_templates(id) ON DELETE CASCADE;


--
-- Name: whatsapp_templates whatsapp_templates_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_templates
    ADD CONSTRAINT whatsapp_templates_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id);


--
-- Name: whatsapp_templates whatsapp_templates_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_templates
    ADD CONSTRAINT whatsapp_templates_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: whatsapp_thread_participants whatsapp_thread_participants_thread_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_thread_participants
    ADD CONSTRAINT whatsapp_thread_participants_thread_id_fkey FOREIGN KEY (thread_id) REFERENCES public.whatsapp_threads(id) ON DELETE CASCADE;


--
-- Name: whatsapp_thread_participants whatsapp_thread_participants_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_thread_participants
    ADD CONSTRAINT whatsapp_thread_participants_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: whatsapp_threads whatsapp_threads_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_threads
    ADD CONSTRAINT whatsapp_threads_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id);


--
-- Name: whatsapp_threads whatsapp_threads_handover_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_threads
    ADD CONSTRAINT whatsapp_threads_handover_id_fkey FOREIGN KEY (handover_id) REFERENCES public.sales_handovers(id) ON DELETE SET NULL;


--
-- Name: whatsapp_threads whatsapp_threads_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.whatsapp_threads
    ADD CONSTRAINT whatsapp_threads_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: workflow_branches workflow_branches_false_step_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workflow_branches
    ADD CONSTRAINT workflow_branches_false_step_id_fkey FOREIGN KEY (false_step_id) REFERENCES public.workflow_steps(id);


--
-- Name: workflow_branches workflow_branches_step_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workflow_branches
    ADD CONSTRAINT workflow_branches_step_id_fkey FOREIGN KEY (step_id) REFERENCES public.workflow_steps(id) ON DELETE CASCADE;


--
-- Name: workflow_branches workflow_branches_true_step_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workflow_branches
    ADD CONSTRAINT workflow_branches_true_step_id_fkey FOREIGN KEY (true_step_id) REFERENCES public.workflow_steps(id);


--
-- Name: workflow_executions workflow_executions_triggered_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workflow_executions
    ADD CONSTRAINT workflow_executions_triggered_by_fkey FOREIGN KEY (triggered_by) REFERENCES public.users(id);


--
-- Name: workflow_executions workflow_executions_workflow_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workflow_executions
    ADD CONSTRAINT workflow_executions_workflow_id_fkey FOREIGN KEY (workflow_id) REFERENCES public.workflows(id) ON DELETE CASCADE;


--
-- Name: workflow_rules workflow_rules_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workflow_rules
    ADD CONSTRAINT workflow_rules_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id);


--
-- Name: workflow_rules workflow_rules_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workflow_rules
    ADD CONSTRAINT workflow_rules_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: workflow_rules workflow_rules_step_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workflow_rules
    ADD CONSTRAINT workflow_rules_step_id_fkey FOREIGN KEY (step_id) REFERENCES public.workflow_steps(id) ON DELETE CASCADE;


--
-- Name: workflow_steps workflow_steps_on_fail_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workflow_steps
    ADD CONSTRAINT workflow_steps_on_fail_fkey FOREIGN KEY (on_fail) REFERENCES public.workflow_steps(id);


--
-- Name: workflow_steps workflow_steps_on_pass_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workflow_steps
    ADD CONSTRAINT workflow_steps_on_pass_fkey FOREIGN KEY (on_pass) REFERENCES public.workflow_steps(id);


--
-- Name: workflow_steps workflow_steps_workflow_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workflow_steps
    ADD CONSTRAINT workflow_steps_workflow_id_fkey FOREIGN KEY (workflow_id) REFERENCES public.workflows(id) ON DELETE CASCADE;


--
-- Name: workflows workflows_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workflows
    ADD CONSTRAINT workflows_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id);


--
-- Name: workflows workflows_org_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workflows
    ADD CONSTRAINT workflows_org_id_fkey FOREIGN KEY (org_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: account_hierarchy; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.account_hierarchy ENABLE ROW LEVEL SECURITY;

--
-- Name: account_hierarchy account_hierarchy_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY account_hierarchy_org_isolation ON public.account_hierarchy USING (((org_id)::text = current_setting('app.current_org_id'::text, true)));


--
-- Name: accounts; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.accounts ENABLE ROW LEVEL SECURITY;

--
-- Name: action_config; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.action_config ENABLE ROW LEVEL SECURITY;

--
-- Name: action_suggestions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.action_suggestions ENABLE ROW LEVEL SECURITY;

--
-- Name: actions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.actions ENABLE ROW LEVEL SECURITY;

--
-- Name: ai_processing_log; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.ai_processing_log ENABLE ROW LEVEL SECURITY;

--
-- Name: baseline_reports; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.baseline_reports ENABLE ROW LEVEL SECURITY;

--
-- Name: baseline_reports baseline_reports_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY baseline_reports_org_isolation ON public.baseline_reports USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: baseline_snapshots; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.baseline_snapshots ENABLE ROW LEVEL SECURITY;

--
-- Name: baseline_snapshots baseline_snapshots_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY baseline_snapshots_org_isolation ON public.baseline_snapshots USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: calendar_sync_history; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.calendar_sync_history ENABLE ROW LEVEL SECURITY;

--
-- Name: case_status_history case_history_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY case_history_org_isolation ON public.case_status_history USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: case_notes; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.case_notes ENABLE ROW LEVEL SECURITY;

--
-- Name: case_notes case_notes_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY case_notes_org_isolation ON public.case_notes USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: case_plays; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.case_plays ENABLE ROW LEVEL SECURITY;

--
-- Name: case_plays case_plays_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY case_plays_org_isolation ON public.case_plays USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: case_status_history; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.case_status_history ENABLE ROW LEVEL SECURITY;

--
-- Name: cases; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.cases ENABLE ROW LEVEL SECURITY;

--
-- Name: cases cases_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY cases_org_isolation ON public.cases USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: communication_stewards; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.communication_stewards ENABLE ROW LEVEL SECURITY;

--
-- Name: communication_stewards communication_stewards_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY communication_stewards_org_isolation ON public.communication_stewards USING ((org_id = (current_setting('app.current_org_id'::text, true))::integer));


--
-- Name: competitors; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.competitors ENABLE ROW LEVEL SECURITY;

--
-- Name: contacts; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.contacts ENABLE ROW LEVEL SECURITY;

--
-- Name: contract_plays; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.contract_plays ENABLE ROW LEVEL SECURITY;

--
-- Name: contract_plays contract_plays_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY contract_plays_org_isolation ON public.contract_plays USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: conversation_bindings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.conversation_bindings ENABLE ROW LEVEL SECURITY;

--
-- Name: conversation_bindings conversation_bindings_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY conversation_bindings_org_isolation ON public.conversation_bindings USING ((org_id = (current_setting('app.current_org_id'::text, true))::integer));


--
-- Name: conversation_project_candidates conversation_candidates_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY conversation_candidates_org_isolation ON public.conversation_project_candidates USING ((org_id = (current_setting('app.current_org_id'::text, true))::integer));


--
-- Name: conversation_project_candidates; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.conversation_project_candidates ENABLE ROW LEVEL SECURITY;

--
-- Name: crm_connections; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.crm_connections ENABLE ROW LEVEL SECURITY;

--
-- Name: crm_connections crm_connections_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY crm_connections_org_isolation ON public.crm_connections USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: crm_schema_snapshots; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.crm_schema_snapshots ENABLE ROW LEVEL SECURITY;

--
-- Name: crm_schema_snapshots crm_schema_snapshots_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY crm_schema_snapshots_org_isolation ON public.crm_schema_snapshots USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: deal_health_config; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.deal_health_config ENABLE ROW LEVEL SECURITY;

--
-- Name: deal_stage_history; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.deal_stage_history ENABLE ROW LEVEL SECURITY;

--
-- Name: deal_stage_history deal_stage_history_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY deal_stage_history_org_isolation ON public.deal_stage_history USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: deals; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.deals ENABLE ROW LEVEL SECURITY;

--
-- Name: email_filter_log; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.email_filter_log ENABLE ROW LEVEL SECURITY;

--
-- Name: email_sync_history; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.email_sync_history ENABLE ROW LEVEL SECURITY;

--
-- Name: emails; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.emails ENABLE ROW LEVEL SECURITY;

--
-- Name: meeting_transcripts; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.meeting_transcripts ENABLE ROW LEVEL SECURITY;

--
-- Name: meetings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.meetings ENABLE ROW LEVEL SECURITY;

--
-- Name: msteams_message_attachments msteams_attachments_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY msteams_attachments_org_isolation ON public.msteams_message_attachments USING ((org_id = (current_setting('app.current_org_id'::text, true))::integer));


--
-- Name: msteams_connections; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.msteams_connections ENABLE ROW LEVEL SECURITY;

--
-- Name: msteams_connections msteams_connections_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY msteams_connections_org_isolation ON public.msteams_connections USING ((org_id = (current_setting('app.current_org_id'::text, true))::integer));


--
-- Name: msteams_conversation_participants; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.msteams_conversation_participants ENABLE ROW LEVEL SECURITY;

--
-- Name: msteams_conversations; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.msteams_conversations ENABLE ROW LEVEL SECURITY;

--
-- Name: msteams_conversations msteams_conversations_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY msteams_conversations_org_isolation ON public.msteams_conversations USING ((org_id = (current_setting('app.current_org_id'::text, true))::integer));


--
-- Name: msteams_message_attachments; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.msteams_message_attachments ENABLE ROW LEVEL SECURITY;

--
-- Name: msteams_messages; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.msteams_messages ENABLE ROW LEVEL SECURITY;

--
-- Name: msteams_messages msteams_messages_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY msteams_messages_org_isolation ON public.msteams_messages USING ((org_id = (current_setting('app.current_org_id'::text, true))::integer));


--
-- Name: msteams_conversation_participants msteams_participants_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY msteams_participants_org_isolation ON public.msteams_conversation_participants USING ((org_id = (current_setting('app.current_org_id'::text, true))::integer));


--
-- Name: msteams_subscriptions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.msteams_subscriptions ENABLE ROW LEVEL SECURITY;

--
-- Name: msteams_subscriptions msteams_subscriptions_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY msteams_subscriptions_org_isolation ON public.msteams_subscriptions USING ((org_id = (current_setting('app.current_org_id'::text, true))::integer));


--
-- Name: msteams_threads; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.msteams_threads ENABLE ROW LEVEL SECURITY;

--
-- Name: msteams_threads msteams_threads_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY msteams_threads_org_isolation ON public.msteams_threads USING ((org_id = (current_setting('app.current_org_id'::text, true))::integer));


--
-- Name: oauth_tokens; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.oauth_tokens ENABLE ROW LEVEL SECURITY;

--
-- Name: accounts org_isolation_accounts; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY org_isolation_accounts ON public.accounts USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: action_config org_isolation_action_config; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY org_isolation_action_config ON public.action_config USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: action_suggestions org_isolation_action_suggestions; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY org_isolation_action_suggestions ON public.action_suggestions USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: actions org_isolation_actions; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY org_isolation_actions ON public.actions USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: ai_processing_log org_isolation_ai_processing_log; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY org_isolation_ai_processing_log ON public.ai_processing_log USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: calendar_sync_history org_isolation_calendar_sync_history; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY org_isolation_calendar_sync_history ON public.calendar_sync_history USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: competitors org_isolation_competitors; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY org_isolation_competitors ON public.competitors USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: contacts org_isolation_contacts; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY org_isolation_contacts ON public.contacts USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: deal_health_config org_isolation_deal_health_config; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY org_isolation_deal_health_config ON public.deal_health_config USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: deals org_isolation_deals; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY org_isolation_deals ON public.deals USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: email_filter_log org_isolation_email_filter_log; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY org_isolation_email_filter_log ON public.email_filter_log USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: email_sync_history org_isolation_email_sync_history; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY org_isolation_email_sync_history ON public.email_sync_history USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: emails org_isolation_emails; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY org_isolation_emails ON public.emails USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: meeting_transcripts org_isolation_meeting_transcripts; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY org_isolation_meeting_transcripts ON public.meeting_transcripts USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: meetings org_isolation_meetings; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY org_isolation_meetings ON public.meetings USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: oauth_tokens org_isolation_oauth_tokens; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY org_isolation_oauth_tokens ON public.oauth_tokens USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: prompts org_isolation_prompts; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY org_isolation_prompts ON public.prompts USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: proposals org_isolation_proposals; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY org_isolation_proposals ON public.proposals USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: storage_files org_isolation_storage_files; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY org_isolation_storage_files ON public.storage_files USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: strap_actions org_isolation_strap_actions; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY org_isolation_strap_actions ON public.strap_actions USING ((strap_id IN ( SELECT straps.id
   FROM public.straps
  WHERE (straps.org_id = (current_setting('app.current_org_id'::text, true))::integer))));


--
-- Name: straps org_isolation_straps; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY org_isolation_straps ON public.straps USING ((org_id = (current_setting('app.current_org_id'::text, true))::integer));


--
-- Name: user_prompts org_isolation_user_prompts; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY org_isolation_user_prompts ON public.user_prompts USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: org_skill_installs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.org_skill_installs ENABLE ROW LEVEL SECURITY;

--
-- Name: org_skill_installs org_skill_installs_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY org_skill_installs_org_isolation ON public.org_skill_installs USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: playbook_stages; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.playbook_stages ENABLE ROW LEVEL SECURITY;

--
-- Name: playbook_stages playbook_stages_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY playbook_stages_org_isolation ON public.playbook_stages USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: prompts; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.prompts ENABLE ROW LEVEL SECURITY;

--
-- Name: proposals; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.proposals ENABLE ROW LEVEL SECURITY;

--
-- Name: skill_bundles; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.skill_bundles ENABLE ROW LEVEL SECURITY;

--
-- Name: skill_bundles skill_bundles_visibility; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY skill_bundles_visibility ON public.skill_bundles USING (((owner_org_id IS NULL) OR (owner_org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer)));


--
-- Name: skill_runs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.skill_runs ENABLE ROW LEVEL SECURITY;

--
-- Name: skill_runs skill_runs_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY skill_runs_org_isolation ON public.skill_runs USING ((org_id = (current_setting('app.current_org_id'::text))::integer)) WITH CHECK ((org_id = (current_setting('app.current_org_id'::text))::integer));


--
-- Name: sla_tiers; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.sla_tiers ENABLE ROW LEVEL SECURITY;

--
-- Name: sla_tiers sla_tiers_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY sla_tiers_org_isolation ON public.sla_tiers USING ((org_id = (NULLIF(current_setting('app.current_org_id'::text, true), ''::text))::integer));


--
-- Name: storage_files; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.storage_files ENABLE ROW LEVEL SECURITY;

--
-- Name: strap_actions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.strap_actions ENABLE ROW LEVEL SECURITY;

--
-- Name: straps; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.straps ENABLE ROW LEVEL SECURITY;

--
-- Name: user_prompts; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.user_prompts ENABLE ROW LEVEL SECURITY;

--
-- Name: whatsapp_capture_requests wa_capture_requests_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY wa_capture_requests_org_isolation ON public.whatsapp_capture_requests USING ((org_id = (current_setting('app.current_org_id'::text, true))::integer));


--
-- Name: whatsapp_session_group_members wa_group_members_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY wa_group_members_org_isolation ON public.whatsapp_session_group_members USING ((org_id = (current_setting('app.current_org_id'::text, true))::integer));


--
-- Name: whatsapp_capture_requests; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.whatsapp_capture_requests ENABLE ROW LEVEL SECURITY;

--
-- Name: whatsapp_session_group_members; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.whatsapp_session_group_members ENABLE ROW LEVEL SECURITY;

--
-- Name: whatsapp_session_groups; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.whatsapp_session_groups ENABLE ROW LEVEL SECURITY;

--
-- Name: whatsapp_session_groups whatsapp_session_groups_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY whatsapp_session_groups_org_isolation ON public.whatsapp_session_groups USING ((org_id = (current_setting('app.current_org_id'::text, true))::integer));


--
-- Name: whatsapp_sessions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.whatsapp_sessions ENABLE ROW LEVEL SECURITY;

--
-- Name: whatsapp_sessions whatsapp_sessions_org_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY whatsapp_sessions_org_isolation ON public.whatsapp_sessions USING ((org_id = (current_setting('app.current_org_id'::text, true))::integer));


--
-- PostgreSQL database dump complete
--

\unrestrict cwUnHIHyDlcJhYgq77zytULiotmlownl2dxwnFhlONQJpK6U7Bn8180bdncSQrN

