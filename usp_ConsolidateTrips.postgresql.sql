-- PostgreSQL conversion of SQL Server procedure [dbo].[usp_ConsolidateTrips].
--
-- Notes:
-- 1. This script preserves SQL Server-style object casing by quoting identifiers.
--    If your PostgreSQL migration lower-cased names, change objects such as
--    dbo."TrnTrip" to dbo.trntrip and columns such as "TripID" to tripid.
-- 2. PostgreSQL procedures run in the caller's transaction. The explicit
--    BEGIN TRANSACTION/COMMIT/ROLLBACK from T-SQL is intentionally omitted;
--    the EXCEPTION block rolls back statements inside the PL/pgSQL block.
-- 3. Dependent SQL Server routines must also exist in PostgreSQL:
--      dbo."svf_GenerateSeriesNextCode"(...)
--      dbo."usp_UpdateLastSeriesNum"(...)

CREATE OR REPLACE PROCEDURE dbo."usp_ConsolidateTrips"(
    IN p_base_trip_id integer DEFAULT 0,
    IN p_trip_list text DEFAULT NULL,
    IN p_created_by varchar(30) DEFAULT NULL,
    IN p_call_source varchar(50) DEFAULT NULL,
    INOUT p_retval text DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_status_name varchar(50) := NULL;
    v_status_code varchar(50) := NULL;
    v_trip_number varchar(50) := NULL;
    v_trip_id integer := 0;
    v_trip_type_id integer := NULL;
    v_distance_unit varchar(10) := NULL;
    v_company_code varchar(50) := NULL;

    v_trip_ids integer[];

    v_first_pickup_code varchar(50) := '';
    v_last_delivery_code varchar(50) := '';
    v_first_pickup_date timestamp := NULL;
    v_last_delivery_date timestamp := NULL;
    v_first_pickup_location varchar(100) := '';
    v_last_delivery_location varchar(100) := '';
    v_bol_pod_numbers text := '';

    v_td_count integer := 0;
    v_td record;
    v_existing_td_id integer;
    v_is_auto boolean := false;
    v_trip_item_status varchar(50) := NULL;
    v_exception_context text := NULL;
    v_exception_line text := '';
BEGIN
    -- Get CompanyCode from the base trip to use throughout the flow.
    SELECT "CompanyCode"
      INTO v_company_code
      FROM dbo."TrnTrip"
     WHERE "TripID" = p_base_trip_id
     LIMIT 1;

    IF v_company_code IS NULL OR v_company_code = '' THEN
        SELECT "CompanyCode"
          INTO v_company_code
          FROM dbo."MSTCompany"
         WHERE "IsParent" = 1
           AND "IsActive" = 1
           AND "IsDeleted" = 0
         LIMIT 1;
    END IF;

    -- Convert the comma-delimited trip list to an array and add the base trip.
    SELECT array_agg(DISTINCT trip_id)
      INTO v_trip_ids
      FROM (
            SELECT btrim(value)::integer AS trip_id
              FROM regexp_split_to_table(coalesce(p_trip_list, ''), ',') AS split(value)
             WHERE btrim(value) <> ''
            UNION ALL
            SELECT p_base_trip_id
           ) AS trips;

    -- Get BOL/POD numbers from all trips.
    SELECT coalesce(string_agg("BOLPODNumber"::text, ', ' ORDER BY "TripID"), '')
      INTO v_bol_pod_numbers
      FROM dbo."TrnTrip"
     WHERE "TripID" = ANY(v_trip_ids)
       AND "BOLPODNumber" IS NOT NULL
       AND "BOLPODNumber" <> '';

    -- Get first pickup and last delivery data from trips to be consolidated.
    SELECT "StopCode", "DOR"
      INTO v_first_pickup_code, v_first_pickup_date
      FROM dbo."TrnTripDetail"
     WHERE "ActionType" = 'P'
       AND "TripID" = ANY(v_trip_ids)
     ORDER BY "DOR"
     LIMIT 1;

    SELECT "StopCode", "DOR"
      INTO v_last_delivery_code, v_last_delivery_date
      FROM dbo."TrnTripDetail"
     WHERE "ActionType" = 'D'
       AND "TripID" = ANY(v_trip_ids)
     ORDER BY "DOR" DESC
     LIMIT 1;

    SELECT "FullAddress"
      INTO v_first_pickup_location
      FROM dbo."vw_LocationDetails"
     WHERE "PrimaryInfoCode" = v_first_pickup_code
     LIMIT 1;

    SELECT "FullAddress"
      INTO v_last_delivery_location
      FROM dbo."vw_LocationDetails"
     WHERE "PrimaryInfoCode" = v_last_delivery_code
     LIMIT 1;

    -- Get base trip info for new trip from base trip.
    SELECT "TripTypeID", "DistanceUnit", "TripStatus"
      INTO v_trip_type_id, v_distance_unit, v_status_name
      FROM dbo."TrnTrip"
     WHERE "TripID" = p_base_trip_id
     LIMIT 1;

    SELECT "StatusCode"
      INTO v_status_code
      FROM dbo."MstStatusLookup"
     WHERE "RefType" = 'TRP'
       AND "StatusName" = v_status_name
     LIMIT 1;

    -- Generate new trip number.
    SELECT dbo."svf_GenerateSeriesNextCode"('TrnTrip', 'TripNumber', v_company_code)
      INTO v_trip_number;

    -- Insert data into the new trip collected from consolidated trips.
    INSERT INTO dbo."TrnTrip" (
        "CreatedBy",
        "TripNumber",
        "CompanyCode",
        "TripTypeID",
        "TripStatus",
        "FirstPickupLocation",
        "LastDeliveryLocation",
        "FirstPickupCode",
        "LastDeliveryCode",
        "FirstPickupDate",
        "LastDeliveryDate",
        "DistanceUnit",
        "CallSource",
        "BOLPODNumber"
    )
    VALUES (
        p_created_by,
        v_trip_number,
        v_company_code,
        v_trip_type_id,
        v_status_name,
        v_first_pickup_location,
        v_last_delivery_location,
        v_first_pickup_code,
        v_last_delivery_code,
        v_first_pickup_date,
        v_last_delivery_date,
        v_distance_unit,
        p_call_source,
        v_bol_pod_numbers
    )
    RETURNING "TripID" INTO v_trip_id;

    -- Preserve the original T-SQL predicate. Note that "ParentTripID" IN (...)
    -- together with COALESCE("ParentTripID", 0) = 0 makes this update a no-op
    -- unless one of the trip IDs is 0.
    UPDATE dbo."TrnTrip"
       SET "ParentTripID" = v_trip_id
     WHERE "ParentTripID" = ANY(v_trip_ids)
       AND "IsActive" = 1
       AND "IsDeleted" = 0
       AND coalesce("ParentTripID", 0) = 0
       AND "TripID" <> v_trip_id;

    -- Remove the consolidated trips from active data.
    UPDATE dbo."TrnTrip"
       SET "IsConsolidated" = 1,
           "ParentTripID" = v_trip_id,
           "IsActive" = 0,
           "IsDeleted" = 1,
           "ModifiedBy" = p_created_by,
           "ModifiedOn" = (now() AT TIME ZONE 'UTC')
     WHERE "TripID" = ANY(v_trip_ids);

    -- Insert trip assets: driver, truck, trailer, and carrier.
    INSERT INTO dbo."TrnTripAssets" (
        "CreatedBy",
        "TripID",
        "RefType",
        "RefCode",
        "IsCustom",
        "PreferenceSeq"
    )
    SELECT p_created_by,
           v_trip_id,
           "RefType",
           "RefCode",
           "IsCustom",
           "PreferenceSeq"
      FROM dbo."TrnTripAssets"
     WHERE "TripID" = p_base_trip_id;

    -- Remove the assets assigned to all consolidated trips.
    UPDATE dbo."TrnTripAssets"
       SET "IsActive" = 0,
           "IsDeleted" = 1,
           "ModifiedBy" = p_created_by,
           "ModifiedOn" = (now() AT TIME ZONE 'UTC')
     WHERE "TripID" = ANY(v_trip_ids);

    -- Insert data into TrnTripStatus.
    IF v_status_code = 'TRP4' THEN
        INSERT INTO dbo."TrnTripStatus" ("CreatedBy", "TripID", "StatusCode", "CreatedOn")
        VALUES (p_created_by, v_trip_id, 'TRP1', (now() AT TIME ZONE 'UTC'));

        INSERT INTO dbo."TrnTripStatus" ("CreatedBy", "TripID", "StatusCode", "CreatedOn")
        VALUES (p_created_by, v_trip_id, 'TRP2', (now() AT TIME ZONE 'UTC'));

        INSERT INTO dbo."TrnTripStatus" ("CreatedBy", "TripID", "StatusCode", "CreatedOn")
        VALUES (p_created_by, v_trip_id, 'TRP3', (now() AT TIME ZONE 'UTC'));
    ELSIF v_status_code = 'TRP3' THEN
        INSERT INTO dbo."TrnTripStatus" ("CreatedBy", "TripID", "StatusCode", "CreatedOn")
        VALUES (p_created_by, v_trip_id, 'TRP1', (now() AT TIME ZONE 'UTC'));

        INSERT INTO dbo."TrnTripStatus" ("CreatedBy", "TripID", "StatusCode", "CreatedOn")
        VALUES (p_created_by, v_trip_id, 'TRP2', (now() AT TIME ZONE 'UTC'));
    ELSIF v_status_code = 'TRP2' THEN
        INSERT INTO dbo."TrnTripStatus" ("CreatedBy", "TripID", "StatusCode", "CreatedOn")
        VALUES (p_created_by, v_trip_id, 'TRP1', (now() AT TIME ZONE 'UTC'));
    END IF;

    IF EXISTS (
        SELECT 1
          FROM dbo."TrnTripStatus"
         WHERE "TripID" = v_trip_id
           AND "StatusCode" = v_status_code
    ) THEN
        UPDATE dbo."TrnTripStatus"
           SET "IsActive" = 0,
               "ModifiedOn" = (now() AT TIME ZONE 'UTC'),
               "ModifiedBy" = p_created_by
         WHERE "TripID" = v_trip_id
           AND "StatusCode" = v_status_code;
    END IF;

    INSERT INTO dbo."TrnTripStatus" ("CreatedBy", "TripID", "StatusCode", "CreatedOn")
    VALUES (p_created_by, v_trip_id, v_status_code, (now() AT TIME ZONE 'UTC'));

    -- Remove trip status for all consolidated trips.
    UPDATE dbo."TrnTripStatus"
       SET "IsActive" = 0,
           "IsDeleted" = 1,
           "ModifiedBy" = p_created_by,
           "ModifiedOn" = (now() AT TIME ZONE 'UTC')
     WHERE "TripID" = ANY(v_trip_ids);

    -- Update series number for trip.
    CALL dbo."usp_UpdateLastSeriesNum"(
        v_trip_number,
        'TrnTrip',
        'TripNumber',
        v_company_code,
        p_created_by
    );

    -- Insert eligible trip details into the new trip.
    FOR v_td IN
        SELECT "TripDetailID",
               "ActionType",
               "StopType",
               "StopCode",
               "DOR"
          FROM dbo."TrnTripDetail"
         WHERE "TripID" = ANY(v_trip_ids)
           AND "IsActive" = 1
           AND "IsDeleted" = 0
    LOOP
        v_td_count := v_td_count + 1;
        v_existing_td_id := NULL;

        SELECT "TripDetailID"
          INTO v_existing_td_id
          FROM dbo."TrnTripDetail"
         WHERE "ActionType" = v_td."ActionType"
           AND "StopType" = v_td."StopType"
           AND "StopCode" = v_td."StopCode"
           AND "DOR" = v_td."DOR"
           AND "TripID" = v_trip_id
         LIMIT 1;

        IF v_existing_td_id IS NULL THEN
            INSERT INTO dbo."TrnTripDetail" (
                "CreatedBy",
                "TripID",
                "ActionType",
                "StopType",
                "StopCode",
                "Distance",
                "DistanceUnit",
                "DOR",
                "ArrivalDate",
                "DepartureDate",
                "StopNotes",
                "CallSource"
            )
            VALUES (
                p_created_by,
                v_trip_id,
                v_td."ActionType",
                v_td."StopType",
                v_td."StopCode",
                0,
                v_distance_unit,
                v_td."DOR",
                NULL,
                NULL,
                '',
                p_call_source
            )
            RETURNING "TripDetailID" INTO v_existing_td_id;
        END IF;

        -- Link item with trip and update in trip detail table.
        INSERT INTO dbo."TrnTripOrderItemDetail" (
            "CreatedBy",
            "OrderItemID",
            "TripDetailID",
            "TripID",
            "OrderID",
            "RouteType"
        )
        SELECT p_created_by,
               "OrderItemID",
               v_existing_td_id,
               v_trip_id,
               "OrderID",
               CASE
                   WHEN "RouteType" IS NULL OR "RouteType" = '' THEN 'PTOD'
                   ELSE "RouteType"
               END
          FROM dbo."TrnTripOrderItemDetail"
         WHERE "TripDetailID" = v_td."TripDetailID";

        -- Remove old trip-detail links.
        UPDATE dbo."TrnTripOrderItemDetail"
           SET "IsActive" = 0,
               "IsDeleted" = 1,
               "ModifiedBy" = p_created_by,
               "ModifiedOn" = (now() AT TIME ZONE 'UTC')
         WHERE "TripDetailID" = v_td."TripDetailID";

        -- Remove old trip detail.
        UPDATE dbo."TrnTripDetail"
           SET "IsActive" = 0,
               "IsDeleted" = 1,
               "ModifiedBy" = p_created_by,
               "ModifiedOn" = (now() AT TIME ZONE 'UTC')
         WHERE "TripDetailID" = v_td."TripDetailID";
    END LOOP;

    IF v_td_count > 0 THEN
        SELECT CASE
                   WHEN "OrderFormType" = 'General' THEN false
                   WHEN "OrderFormType" = 'Auto' THEN true
               END
          INTO v_is_auto
          FROM dbo."TrnOrder"
         WHERE "OrderID" IN (
               SELECT "OrderID"
                 FROM dbo."TrnTripOrderItemDetail"
                WHERE "TripID" = v_trip_id
                  AND "IsActive" = 1
                  AND "IsDeleted" = 0
                LIMIT 1
         )
         LIMIT 1;

        -- The original T-SQL performs this update regardless of v_is_auto.
        UPDATE dbo."TrnTripDetail" AS tp
           SET "Chain" = b.chain
          FROM (
                SELECT row_number() OVER (
                           ORDER BY "DOR",
                                    CASE WHEN "ActionType" = 'P' THEN 1 ELSE 2 END
                       ) AS chain,
                       "TripDetailID"
                  FROM dbo."TrnTripDetail"
                 WHERE "TripID" = v_trip_id
               ) AS b
         WHERE tp."TripDetailID" = b."TripDetailID"
           AND tp."TripID" = v_trip_id;

        SELECT "TripStatus"
          INTO v_trip_item_status
          FROM dbo."TrnTrip"
         WHERE "TripID" = p_base_trip_id
         LIMIT 1;

        -- Update last trip number in order item.
        UPDATE dbo."TrnOrderItem"
           SET "LastTripNumber" = v_trip_number,
               "ItemStatus" = v_trip_item_status
         WHERE "OrderItemID" IN (
               SELECT "OrderItemID"
                 FROM dbo."TrnTripOrderItemDetail"
                WHERE "TripID" = v_trip_id
                  AND "IsActive" = 1
                  AND "IsDeleted" = 0
         );

        -- Update consolidated trip with updated trip details.
        SELECT "StopCode", "DOR"
          INTO v_first_pickup_code, v_first_pickup_date
          FROM dbo."TrnTripDetail"
         WHERE "TripID" = v_trip_id
         ORDER BY "Chain"
         LIMIT 1;

        SELECT "StopCode", "DOR"
          INTO v_last_delivery_code, v_last_delivery_date
          FROM dbo."TrnTripDetail"
         WHERE "TripID" = v_trip_id
         ORDER BY "Chain" DESC
         LIMIT 1;

        SELECT "FullAddress"
          INTO v_first_pickup_location
          FROM dbo."vw_LocationDetails"
         WHERE "PrimaryInfoCode" = v_first_pickup_code
         LIMIT 1;

        SELECT "FullAddress"
          INTO v_last_delivery_location
          FROM dbo."vw_LocationDetails"
         WHERE "PrimaryInfoCode" = v_last_delivery_code
         LIMIT 1;

        UPDATE dbo."TrnTrip"
           SET "FirstPickupCode" = v_first_pickup_code,
               "FirstPickupDate" = v_first_pickup_date,
               "FirstPickupLocation" = v_first_pickup_location,
               "LastDeliveryCode" = v_last_delivery_code,
               "LastDeliveryDate" = v_last_delivery_date,
               "LastDeliveryLocation" = v_last_delivery_location,
               "ModifiedOn" = (now() AT TIME ZONE 'UTC'),
               "ModifiedBy" = p_created_by
         WHERE "TripID" = v_trip_id;
    END IF;

    p_retval := 'True|Trip consolidated successfully. The consolidated trip number is '
                || v_trip_number || '|' || v_trip_number || '|' || v_trip_id::varchar;
EXCEPTION
    WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS v_exception_context = PG_EXCEPTION_CONTEXT;
        v_exception_line := coalesce(substring(v_exception_context FROM 'line ([0-9]+)'), '');
        p_retval := 'False|Technical Error-' || SQLERRM || '|'
                    || coalesce(SQLSTATE, '') || ' LineNo : '
                    || v_exception_line
                    || '|';
END;
$$;
