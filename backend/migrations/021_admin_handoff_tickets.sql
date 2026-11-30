CREATE TABLE admin_handoff_tickets (
  id TEXT PRIMARY KEY,
  ticket_hash TEXT UNIQUE NOT NULL,
  member_id TEXT NOT NULL REFERENCES unit_members(id),
  created_at BIGINT NOT NULL,
  expires_at BIGINT NOT NULL,
  consumed_at BIGINT
);
CREATE INDEX admin_handoff_tickets_member ON admin_handoff_tickets(member_id);
CREATE INDEX admin_handoff_tickets_expiry ON admin_handoff_tickets(expires_at);

-- Extend member revocation trigger so pending mobile handoff tickets are also invalidated immediately.
CREATE OR REPLACE FUNCTION revoke_changed_member_admin_sessions() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  now_ms BIGINT;
BEGIN
  IF NEW.status IS DISTINCT FROM OLD.status OR NEW.review_status IS DISTINCT FROM OLD.review_status
    OR NEW.role IS DISTINCT FROM OLD.role OR NEW.unit_id IS DISTINCT FROM OLD.unit_id THEN
    now_ms := (extract(epoch FROM clock_timestamp()) * 1000)::bigint;
    UPDATE admin_sessions SET revoked_at=now_ms
      WHERE member_id=NEW.id AND revoked_at IS NULL;
    UPDATE admin_challenges SET state='cancelled' WHERE member_id=NEW.id AND state='confirmed';
    UPDATE admin_handoff_tickets SET consumed_at=now_ms
      WHERE member_id=NEW.id AND consumed_at IS NULL;
  END IF;
  RETURN NEW;
END;
$$;
