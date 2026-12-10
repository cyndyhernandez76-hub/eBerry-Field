BEGIN;
-- Preserve existing field RPC names, permissions, and receipt shape.
CREATE OR REPLACE FUNCTION public.driver_save_inspection_result(p_inspection_id uuid,p_item_id uuid,p_status text,p_defect_note text DEFAULT NULL,p_photo_url text DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE h fleet.inspection%ROWTYPE; critical boolean; s text:=p_status; result_key uuid;
BEGIN
  SELECT * INTO STRICT h FROM fleet.inspection WHERE inspection_id=p_inspection_id FOR UPDATE;
  IF h.completed_at IS NOT NULL THEN RAISE EXCEPTION 'Inspection is already signed.'; END IF;
  SELECT i.is_critical INTO STRICT critical FROM fleet.inspection_item i WHERE i.item_id=p_item_id AND i.template_id=h.template_id
    AND CASE WHEN h.inspection_type='pretrip' THEN i.applies_to_pretrip ELSE i.applies_to_posttrip END;
  IF s='defect' THEN s:=CASE WHEN critical THEN 'defect_major' ELSE 'defect_minor' END; END IF;
  IF s IS NULL OR s NOT IN ('ok','na','defect_major','defect_minor') OR (s LIKE 'defect_%' AND nullif(trim(p_defect_note),'') IS NULL) THEN
    RAISE EXCEPTION 'Invalid answer or missing defect description.';
  END IF;
  INSERT INTO fleet.inspection_result AS r (inspection_id,item_id,status,defect_note,photo_url)
    VALUES(p_inspection_id,p_item_id,s,CASE WHEN s LIKE 'defect_%' THEN trim(p_defect_note) END,p_photo_url)
    ON CONFLICT(inspection_id,item_id) DO UPDATE SET status=excluded.status, defect_note=excluded.defect_note, photo_url=coalesce(excluded.photo_url,r.photo_url)
    RETURNING result_id INTO result_key;
  RETURN result_key;
END $$;

CREATE OR REPLACE FUNCTION public.driver_complete_inspection(p_inspection_id uuid,p_signature_blob text DEFAULT NULL,p_driver_signature_name text DEFAULT NULL,p_notes text DEFAULT NULL)
RETURNS TABLE(out_inspection_id uuid,out_overall_result text,out_completed_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE h fleet.inspection%ROWTYPE; payload jsonb; ans jsonb; unsafe boolean; needed int; n int; unique_n int;
  r record; sev text; maint uuid; defects int:=0; blocked boolean; outcome text;
BEGIN
  SELECT * INTO STRICT h FROM fleet.inspection WHERE inspection_id=p_inspection_id FOR UPDATE;
  IF h.superseded IS TRUE THEN RAISE EXCEPTION 'This inspection was superseded.'; END IF;
  -- Old clients discarded failed item saves. Do not sign an incomplete or stale draft.
  IF left(coalesce(p_notes,''),1)<>'{' THEN RAISE EXCEPTION 'Refresh the field app before signing.'; END IF;
  payload:=p_notes::jsonb;
  IF payload->>'format' IS DISTINCT FROM 'dvir-v2' OR jsonb_typeof(payload->'safe') IS DISTINCT FROM 'boolean'
    OR jsonb_typeof(payload->'items') IS DISTINCT FROM 'array' OR nullif(trim(p_driver_signature_name),'') IS NULL THEN
    RAISE EXCEPTION 'A complete checklist, safety decision and signature are required.';
  END IF;
  unsafe:=NOT (payload->>'safe')::boolean;
  SELECT count(*) INTO needed FROM fleet.inspection_item i WHERE i.template_id=h.template_id
    AND CASE WHEN h.inspection_type='pretrip' THEN i.applies_to_pretrip ELSE i.applies_to_posttrip END;
  SELECT count(*),count(DISTINCT (j->>'id')::uuid) INTO n,unique_n FROM jsonb_array_elements(payload->'items') j;
  IF needed=0 OR n<>needed OR n<>unique_n THEN RAISE EXCEPTION 'Every checklist item must be answered exactly once.'; END IF;
  IF h.completed_at IS NOT NULL THEN
    IF h.driver_signature_name IS DISTINCT FROM trim(p_driver_signature_name) OR h.notes IS DISTINCT FROM (CASE WHEN unsafe THEN 'NOT_SAFE_TO_OPERATE' ELSE 'SAFE_TO_OPERATE' END)
       OR EXISTS (SELECT 1 FROM jsonb_array_elements(payload->'items') j WHERE NOT EXISTS
         (SELECT FROM fleet.inspection_result s WHERE s.inspection_id=p_inspection_id AND s.item_id=(j->>'id')::uuid AND s.status=j->>'status'
          AND coalesce(s.defect_note,'')=trim(coalesce(j->>'note','')))) THEN RAISE EXCEPTION 'Signed inspection cannot be changed.'; END IF;
    RETURN QUERY SELECT h.inspection_id,h.overall_result,h.completed_at; RETURN;
  END IF;
  FOR ans IN SELECT value FROM jsonb_array_elements(payload->'items') LOOP
    PERFORM public.driver_save_inspection_result(h.inspection_id,(ans->>'id')::uuid,ans->>'status',ans->>'note');
  END LOOP;
  blocked:=unsafe OR EXISTS(SELECT FROM fleet.inspection_defect d WHERE d.vehicle_id=h.vehicle_id AND d.tenant_id=h.tenant_id
    AND d.severity='oos' AND d.status IN ('open','acknowledged','in_repair'));
  FOR r IN SELECT s.status,s.defect_note,i.item_id,i.is_critical,i.label_en FROM fleet.inspection_result s JOIN fleet.inspection_item i USING(item_id)
    WHERE s.inspection_id=h.inspection_id AND s.status IN ('defect_minor','defect_major') LOOP
    defects:=defects+1; maint:=NULL;
    sev:=CASE WHEN r.is_critical OR unsafe THEN 'oos' WHEN r.status='defect_major' THEN 'major' ELSE 'minor' END;
    IF sev='oos' THEN blocked:=true; END IF;
    IF sev IN ('oos','major') THEN
      INSERT INTO fleet.maintenance_event(tenant_id,vehicle_id,event_date,event_type,service_category,description,result_status)
      VALUES(h.tenant_id,h.vehicle_id,h.inspection_date,'other','corrective',r.label_en||': '||r.defect_note,'scheduled') RETURNING maintenance_id INTO maint;
    END IF;
    INSERT INTO fleet.inspection_defect(tenant_id,vehicle_id,first_reported_inspection_id,item_id,severity,description,status,maintenance_event_id)
    VALUES(h.tenant_id,h.vehicle_id,h.inspection_id,r.item_id,sev,r.label_en||': '||r.defect_note,'open',maint);
  END LOOP;
  IF unsafe AND defects=0 THEN RAISE EXCEPTION 'Mark and describe the unsafe item before signing.'; END IF;
  outcome:=CASE WHEN blocked THEN 'fail_oos' WHEN defects>0 THEN 'pass_with_defects' ELSE 'pass' END;
  UPDATE fleet.inspection SET completed_at=now(),updated_at=now(),overall_result=outcome,driver_signature_name=trim(p_driver_signature_name),
    signature_blob=coalesce(p_signature_blob,signature_blob),notes=CASE WHEN unsafe THEN 'NOT_SAFE_TO_OPERATE' ELSE 'SAFE_TO_OPERATE' END
    WHERE inspection_id=h.inspection_id RETURNING completed_at INTO h.completed_at;
  RETURN QUERY SELECT h.inspection_id,outcome,h.completed_at;
END $$;

CREATE OR REPLACE FUNCTION public.driver_last_defects(p_vehicle_id uuid)
RETURNS TABLE(inspection_id uuid,inspection_date date,item_code text,label_en text,label_es text,status text,defect_note text,is_critical boolean)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
  SELECT h.inspection_id,h.inspection_date,i.code,i.label_en,i.label_es,d.severity,d.description,i.is_critical
  FROM fleet.inspection_defect d JOIN fleet.inspection h ON h.inspection_id=d.first_reported_inspection_id
  JOIN fleet.inspection_item i ON i.item_id=d.item_id
  WHERE d.vehicle_id=p_vehicle_id AND d.status IN ('open','acknowledged','in_repair')
  ORDER BY h.inspection_date DESC,i.sort_order;
$$;
COMMIT;
