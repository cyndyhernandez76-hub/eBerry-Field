BEGIN;
CREATE OR REPLACE FUNCTION fleet.start_hauling_trip(p_tenant_id uuid, p_driver_id uuid, p_vehicle_id uuid DEFAULT NULL::uuid, p_origin text DEFAULT NULL::text, p_dest text DEFAULT NULL::text, p_customer text DEFAULT NULL::text, p_planned_start timestamp with time zone DEFAULT NULL::timestamp with time zone, p_planned_end timestamp with time zone DEFAULT NULL::timestamp with time zone, p_planned_miles numeric DEFAULT NULL::numeric, p_odometer_start numeric DEFAULT NULL::numeric, p_crop text DEFAULT NULL::text, p_farm_id uuid DEFAULT NULL::uuid, p_petition_id uuid DEFAULT NULL::uuid, p_load_reference text DEFAULT NULL::text, p_load_type text DEFAULT NULL::text, p_helper_driver_ids uuid[] DEFAULT NULL::uuid[], p_rancho_origin text DEFAULT NULL::text, p_load_type_id uuid DEFAULT NULL::uuid, p_load_description_other text DEFAULT NULL::text, p_origin_worksite_id uuid DEFAULT NULL::uuid, p_destination_worksite_id uuid DEFAULT NULL::uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'fleet', 'accounting', 'public'
AS $function$
declare
  v_trip uuid;
  v_customer uuid;
  v_def_rate numeric;
  v_lt_label text;
  v_lt_is_other boolean;
  v_lt_active boolean;
  v_desc_other text;
  v_load_type_txt text;
begin
  if p_load_type_id is not null then
    select label_en, is_other, is_active into v_lt_label, v_lt_is_other, v_lt_active from fleet.hauling_load_type where load_type_id = p_load_type_id;
    if not found then raise exception 'Unknown load_type_id %', p_load_type_id using errcode = '22023'; end if;
    if not v_lt_active then raise exception 'load_type_id % is inactive', p_load_type_id using errcode = '22023'; end if;
    if v_lt_is_other and (p_load_description_other is null or length(trim(p_load_description_other)) = 0) then
      raise exception 'p_load_description_other is required when load type is "Other"' using errcode = '22023';
    end if;
    if v_lt_is_other then v_desc_other := trim(p_load_description_other); else v_desc_other := null; end if;
    v_load_type_txt := v_lt_label;
  else
    v_load_type_txt := nullif(trim(coalesce(p_load_type,'')),'');
    v_desc_other := null;
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_tenant_id::text||':'||p_driver_id::text,0));
  select trip_id into v_trip from fleet.trip where tenant_id=p_tenant_id and driver_id=p_driver_id
    and coalesce(status::text,'planned') not in ('completed','cancelled')
    order by coalesce(actual_start,created_at) desc nulls last limit 1;
  if found then raise exception 'OPEN_TRIP: %',v_trip; end if;
  if p_vehicle_id is null or not exists(select from fleet.vehicle where vehicle_id=p_vehicle_id and tenant_id=p_tenant_id)
    then raise exception 'Vehicle not verified'; end if;
  if not exists(select from public.driver_check_inspection_today(p_vehicle_id,'pretrip')
    where out_completed_at is not null and out_overall_result in ('pass','pass_with_defects'))
    or exists(select from fleet.inspection_defect where tenant_id=p_tenant_id and vehicle_id=p_vehicle_id
      and severity='oos' and status in ('open','acknowledged','in_repair'))
    then raise exception 'PRETRIP_REQUIRED_OR_OOS'; end if;

  if p_customer is not null and length(trim(p_customer)) > 0 then
    begin
      select customer_id into v_customer from accounting.customers
       where tenant_id = p_tenant_id and (lower(dba_name) = lower(trim(p_customer)) or lower(legal_name) = lower(trim(p_customer))) limit 1;
    exception when others then v_customer := null;
    end;
  end if;

  insert into fleet.trip (tenant_id, driver_id, vehicle_id, status, trip_code, origin_label, destination_label, customer_id, bill_to_name, planned_start, planned_end, planned_miles, odometer_start, crop, farm_id, petition_id, load_reference, load_type, load_type_id, load_description_other, helper_driver_ids, rancho_origin, origin_worksite_id, destination_worksite_id, actual_start, created_at)
  values (p_tenant_id, p_driver_id, p_vehicle_id, 'in_progress'::trip_status, 'HAUL-' || to_char(now(),'YYMMDD') || '-' || substr(gen_random_uuid()::text,1,4), nullif(trim(coalesce(p_origin,'')),''), nullif(trim(coalesce(p_dest,'')),''), v_customer, nullif(trim(coalesce(p_customer,'')),''), p_planned_start, p_planned_end, p_planned_miles, p_odometer_start, nullif(trim(coalesce(p_crop,'')),''), p_farm_id, p_petition_id, nullif(trim(coalesce(p_load_reference,'')),''), v_load_type_txt, p_load_type_id, v_desc_other, p_helper_driver_ids, nullif(trim(coalesce(p_rancho_origin,'')),''), p_origin_worksite_id, p_destination_worksite_id, now(), now())
  returning trip_id into v_trip;

  if v_customer is not null then
    begin
      execute 'select default_rate from accounting.customers where customer_id = $1' into v_def_rate using v_customer;
      if v_def_rate is not null then update fleet.trip set ar_rate = v_def_rate where trip_id = v_trip; end if;
    exception when others then null;
    end;
  end if;

  insert into fleet.trip_event (tenant_id, trip_id, event_type, notes, event_time)
  values (p_tenant_id, v_trip, 'start', 'hauling trip start', now());
  return v_trip;
end;
$function$
;
COMMIT;
