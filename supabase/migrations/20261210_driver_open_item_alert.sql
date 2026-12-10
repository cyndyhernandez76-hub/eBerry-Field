BEGIN;
-- Short-lived read-only capability issued only by a successful qualified PIN login.
CREATE TABLE fleet.driver_alert_session (
  token uuid PRIMARY KEY DEFAULT gen_random_uuid(), driver_id uuid NOT NULL,
  expires_at timestamptz NOT NULL DEFAULT (now()+interval '16 hours')
);
ALTER TABLE fleet.driver_alert_session ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON fleet.driver_alert_session FROM PUBLIC,anon,authenticated;
CREATE FUNCTION public.driver_open_item_alert(p_token uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE drv uuid; items jsonb;
BEGIN
 SELECT driver_id INTO STRICT drv FROM fleet.driver_alert_session WHERE token=p_token AND expires_at>now();
 SELECT coalesce(jsonb_agg(to_jsonb(r) ORDER BY r.opened DESC),'[]'::jsonb) INTO items FROM (
   SELECT * FROM (
     SELECT 'trip'::text kind,t.trip_code code,v.vehicle_code vehicle,t.actual_start opened
       FROM fleet.trip t LEFT JOIN fleet.vehicle v ON v.vehicle_id=t.vehicle_id
       WHERE t.driver_id=drv AND t.status::text IN ('in_progress','paused','arrived')
     UNION ALL
     SELECT i.inspection_type::text,NULL,v.vehicle_code,i.started_at
       FROM fleet.inspection i LEFT JOIN fleet.vehicle v ON v.vehicle_id=i.vehicle_id
       WHERE i.driver_id=drv AND i.completed_at IS NULL AND NOT coalesce(i.superseded,false)
       AND NOT EXISTS (SELECT FROM fleet.inspection s WHERE s.vehicle_id=i.vehicle_id
         AND s.inspection_date=i.inspection_date AND s.inspection_type=i.inspection_type AND s.completed_at IS NOT NULL
         AND NOT coalesce(s.superseded,false) AND s.driver_id=i.driver_id AND s.tenant_id=i.tenant_id)
   ) x ORDER BY opened DESC NULLS LAST LIMIT 10
 ) r;
 RETURN items;
END $$;
CREATE FUNCTION public.driver_login_with_alert(p_pin text) RETURNS SETOF jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE d record; tok uuid;
BEGIN
 FOR d IN SELECT * FROM public.driver_login_by_pin(p_pin) LOOP
   IF d.is_qualified THEN
     DELETE FROM fleet.driver_alert_session WHERE expires_at<=now();
     INSERT INTO fleet.driver_alert_session(driver_id) VALUES(d.driver_id) RETURNING token INTO tok;
     RETURN NEXT to_jsonb(d)||jsonb_build_object('alert_token',tok,'open_items',public.driver_open_item_alert(tok));
   ELSE RETURN NEXT to_jsonb(d); END IF;
 END LOOP;
END $$;
REVOKE ALL ON FUNCTION public.driver_open_item_alert(uuid),public.driver_login_with_alert(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.driver_open_item_alert(uuid),public.driver_login_with_alert(text) TO anon,authenticated;
COMMIT;
