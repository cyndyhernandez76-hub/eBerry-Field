-- Same public API and privileges. Map field labels to the existing ERP taxonomy.
BEGIN;
CREATE OR REPLACE FUNCTION public.submit_maintenance_event(
  p_maintenance_id uuid, p_driver_id uuid, p_vehicle_id uuid, p_event_date date,
  p_service_category text, p_description text, p_odometer_reading numeric DEFAULT NULL,
  p_parts_cost numeric DEFAULT NULL, p_photo_url text DEFAULT NULL, p_notes text DEFAULT NULL
) RETURNS TABLE(out_maintenance_id uuid, out_was_insert boolean, out_synced_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  tenant_key constant uuid := '00000000-0000-0000-0000-000000000001';
  driver_name text;
  kind text; category text; label text; description_value text; note_value text;
  saved_id uuid; inserted boolean;
BEGIN
  IF p_maintenance_id IS NULL OR p_event_date IS NULL THEN
    RAISE EXCEPTION 'Maintenance reference and date are required.';
  END IF;
  SELECT d.full_name INTO STRICT driver_name FROM fleet.driver d
    WHERE d.driver_id=p_driver_id AND d.tenant_id=tenant_key AND d.is_active;
  PERFORM 1 FROM fleet.vehicle v WHERE v.vehicle_id=p_vehicle_id AND v.tenant_id=tenant_key;
  IF NOT FOUND THEN RAISE EXCEPTION 'Vehicle not found.'; END IF;
  CASE p_service_category
    WHEN 'bulb' THEN kind:='electrical'; category:='corrective'; label:='Bulb';
    WHEN 'fluids' THEN kind:='other'; category:=NULL; label:='Fluids';
    WHEN 'other' THEN kind:='other'; category:=NULL; label:='Other';
    ELSE RAISE EXCEPTION 'Unrecognized field maintenance type.';
  END CASE;
  description_value := label || coalesce(': ' || nullif(trim(p_description),''),'');
  note_value := coalesce(p_notes,'') || CASE WHEN p_photo_url IS NOT NULL THEN E'\n[Photo] ' || p_photo_url ELSE '' END;
  INSERT INTO fleet.maintenance_event(maintenance_id,tenant_id,vehicle_id,event_date,event_type,
    service_category,description,vendor_name_raw,technician_name,odometer_reading,parts_cost,total_cost,result_status,notes)
  VALUES(p_maintenance_id,tenant_key,p_vehicle_id,p_event_date,kind,category,description_value,
    'Driver self-reported',driver_name,p_odometer_reading,p_parts_cost,p_parts_cost,'completed',note_value)
  ON CONFLICT (maintenance_id) DO NOTHING RETURNING maintenance_id INTO saved_id;
  inserted := FOUND;
  IF NOT inserted THEN
    SELECT m.maintenance_id INTO saved_id FROM fleet.maintenance_event m
    WHERE m.maintenance_id=p_maintenance_id AND m.tenant_id=tenant_key AND m.vehicle_id=p_vehicle_id
      AND m.event_date=p_event_date AND m.event_type=kind AND m.description=description_value
      AND m.vendor_name_raw='Driver self-reported' AND m.technician_name=driver_name
      AND m.notes IS NOT DISTINCT FROM note_value AND m.odometer_reading IS NOT DISTINCT FROM p_odometer_reading
      AND m.parts_cost IS NOT DISTINCT FROM p_parts_cost;
    IF NOT FOUND THEN RAISE EXCEPTION 'Maintenance reference conflicts with an existing entry.'; END IF;
  END IF;
  RETURN QUERY SELECT saved_id,inserted,now();
END $$;
COMMIT;
