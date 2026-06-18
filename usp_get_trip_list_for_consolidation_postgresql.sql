/*
PostgreSQL conversion of SQL Server procedure:
  [dbo].[usp_GetTripListForConsolidation]

Notes:
  - PostgreSQL procedures do not return tabular result sets directly like SQL Server
    stored procedures. This conversion is implemented as a table-returning function:

      SELECT * FROM "dbo"."usp_GetTripListForConsolidation"(p_tripid := 123);

  - Identifiers are quoted to match a PostgreSQL schema migrated with the original
    SQL Server casing. If your PostgreSQL objects were normalized to lower-case,
    remove the quotes and lower-case identifiers accordingly.
  - SQL Server WITH (NOLOCK) hints have no PostgreSQL equivalent and were removed.
  - SQL Server STUFF(... FOR XML PATH('')) concatenations were converted to
    string_agg(DISTINCT ...).
  - The function keeps raw pickup/delivery timestamps internally for date filtering
    and formats them only in the final returned columns.
*/

CREATE SCHEMA IF NOT EXISTS "dbo";

CREATE OR REPLACE FUNCTION "dbo"."usp_GetTripListForConsolidation"(
    p_tripid integer DEFAULT 0,
    p_trucknumber varchar(100) DEFAULT NULL,
    p_drivername varchar(100) DEFAULT NULL,
    p_pickupcity varchar(100) DEFAULT NULL,
    p_deliverycity varchar(100) DEFAULT NULL,
    p_pickupstate varchar(50) DEFAULT NULL,
    p_deliverystate varchar(50) DEFAULT NULL,
    p_pickupcountry varchar(10) DEFAULT NULL,
    p_deliverycountry varchar(10) DEFAULT NULL,
    p_ordernumber varchar(100) DEFAULT NULL,
    p_customername varchar(100) DEFAULT NULL,
    p_daysdifference integer DEFAULT 365
)
RETURNS TABLE (
    "SortBy" text,
    "TripID" integer,
    "TripNumber" text,
    "TripStatus" text,
    "OrderNumber" text,
    "TripType" text,
    "CustomerOrderRefNo" text,
    "CustomerName" text,
    "CarrierCode" text,
    "CarrierName" text,
    "CarrierPhone" text,
    "FirstDriverCode" text,
    "FirstDriverName" text,
    "CustomFirstDriverName" text,
    "SecondDriverCode" text,
    "SecondDriverName" text,
    "CustomSecondDriverName" text,
    "TruckCode" text,
    "TruckNumber" text,
    "CustomTruckNumber" text,
    "FirstTrailerCode" text,
    "FirstTrailerNumber" text,
    "CustomFirstTrailerNumber" text,
    "SecondTrailerCode" text,
    "SecondTrailerNumber" text,
    "CustomSecondTrailerNumber" text,
    "FirstPickupDate" text,
    "PickupLocationName" text,
    "PickupFullAddress" text,
    "PickupAddressOne" text,
    "PickupAddressTwo" text,
    "PickupCountry" text,
    "PickupCountryCode" text,
    "PickupState" text,
    "PickupStateCode" text,
    "PickupCity" text,
    "PickupPostalCode" text,
    "LastDeliveryDate" text,
    "DeliveryLocationName" text,
    "DeliveryFullAddress" text,
    "DeliveryAddressOne" text,
    "DeliveryAddressTwo" text,
    "DeliveryCountry" text,
    "DeliveryCountryCode" text,
    "DeliveryState" text,
    "DeliveryStateCode" text,
    "DeliveryCity" text,
    "DeliveryPostalCode" text,
    "isLinked" boolean,
    "CompanyCode" text
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_first_pickup_date date;
    v_last_delivery_date date;
    v_first_pickup_city text;
    v_last_delivery_city text;
    v_first_pickup_state text;
    v_last_delivery_state text;
    v_first_pickup_code text;
    v_last_delivery_code text;
    v_trip_type text;
    v_carrier_code text;
    v_company_code text := '';

    v_tzone_offset numeric(5,2);
    v_is_dst boolean;
    v_dst_start_date timestamp;
    v_dst_end_date timestamp;
    v_dst_offset numeric(5,2);
    v_date_format text;
    v_pg_date_format text;

    v_truck_number text;
    v_driver_name text;
    v_driver2_name text;
    v_has_recommended_criteria boolean;
BEGIN
    SELECT
        tz."OffSet",
        tz."IsDST",
        tz."DstStartDate",
        tz."DstEndDate",
        tz."DstOffSet"
    INTO
        v_tzone_offset,
        v_is_dst,
        v_dst_start_date,
        v_dst_end_date,
        v_dst_offset
    FROM "dbo"."MstTimeZone" tz
    INNER JOIN "dbo"."MSTCompanyConfig" mcc
        ON tz."Id"::text = mcc."ConfigValue"::text
    INNER JOIN "dbo"."MSTCompany" mc
        ON mcc."CompanyCode" = mc."CompanyCode"
    WHERE mc."IsParent"::integer = 1
      AND mcc."ConfigName" = 'TimeZone'
    LIMIT 1;

    SELECT ml."DisplayName"
    INTO v_date_format
    FROM "dbo"."MSTCompanyConfig" mcc
    INNER JOIN "dbo"."MSTCompany" mc
        ON mcc."CompanyCode" = mc."CompanyCode"
    INNER JOIN "dbo"."MSTLookUp" ml
        ON mcc."ConfigValue"::text = ml."LUCode"::text
    WHERE mc."IsParent"::integer = 1
      AND mcc."ConfigName" = 'DateFormat'
    LIMIT 1;

    v_pg_date_format := upper(COALESCE(v_date_format, 'MM/DD/YYYY'));

    SELECT
        trip."FirstPickupDate"::date,
        trip."LastDeliveryDate"::date,
        tt."Name",
        trip."FirstPickupCode",
        trip."LastDeliveryCode",
        trip."CompanyCode"
    INTO
        v_first_pickup_date,
        v_last_delivery_date,
        v_trip_type,
        v_first_pickup_code,
        v_last_delivery_code,
        v_company_code
    FROM "dbo"."TrnTrip" trip
    LEFT JOIN "dbo"."MstTripType" tt
        ON tt."TripTypeID" = trip."TripTypeID"
    WHERE trip."TripID" = p_tripid
    LIMIT 1;

    SELECT ccl."City", ccl."StateCode"
    INTO v_first_pickup_city, v_first_pickup_state
    FROM "dbo"."MstPrimaryCCLInfo" ccl
    WHERE ccl."PrimaryInfoCode" = v_first_pickup_code
    LIMIT 1;

    SELECT ccl."City", ccl."StateCode"
    INTO v_last_delivery_city, v_last_delivery_state
    FROM "dbo"."MstPrimaryCCLInfo" ccl
    WHERE ccl."PrimaryInfoCode" = v_last_delivery_code
    LIMIT 1;

    IF v_trip_type IS DISTINCT FROM 'Regular' THEN
        SELECT ta."RefCode"
        INTO v_carrier_code
        FROM "dbo"."TrnTripAssets" ta
        WHERE ta."TripID" = p_tripid
          AND ta."RefType" = 'PRI'
        LIMIT 1;
    END IF;

    v_truck_number := NULLIF(p_trucknumber, '');
    IF v_truck_number IS NULL THEN
        SELECT mt."TruckNumber"
        INTO v_truck_number
        FROM "dbo"."MstTruck" mt
        WHERE mt."TruckCode" IN (
            SELECT ta."RefCode"
            FROM "dbo"."TrnTripAssets" ta
            WHERE ta."RefType" = 'TRK'
              AND ta."IsActive"::integer = 1
              AND ta."IsDeleted"::integer = 0
              AND ta."IsCustom"::integer = 0
              AND ta."TripID" = p_tripid
        )
        LIMIT 1;
    END IF;

    v_driver_name := NULLIF(p_drivername, '');
    IF v_driver_name IS NULL THEN
        SELECT md."FirstName" || ' ' || md."LastName"
        INTO v_driver_name
        FROM "dbo"."MstDriver" md
        WHERE md."DriverCode" IN (
            SELECT ta."RefCode"
            FROM "dbo"."TrnTripAssets" ta
            WHERE ta."RefType" = 'DRV'
              AND ta."IsActive"::integer = 1
              AND ta."IsDeleted"::integer = 0
              AND ta."IsCustom"::integer = 0
              AND ta."PreferenceSeq" = 1
              AND ta."TripID" = p_tripid
        )
        LIMIT 1;
    END IF;

    SELECT md."FirstName" || ' ' || md."LastName"
    INTO v_driver2_name
    FROM "dbo"."MstDriver" md
    WHERE md."DriverCode" IN (
        SELECT ta."RefCode"
        FROM "dbo"."TrnTripAssets" ta
        WHERE ta."RefType" = 'DRV'
          AND ta."IsActive"::integer = 1
          AND ta."IsDeleted"::integer = 0
          AND ta."IsCustom"::integer = 0
          AND ta."PreferenceSeq" = 2
          AND ta."TripID" = p_tripid
    )
    LIMIT 1;

    v_has_recommended_criteria :=
        COALESCE(v_first_pickup_city, '') <> ''
        OR COALESCE(v_first_pickup_state, '') <> ''
        OR COALESCE(v_last_delivery_city, '') <> ''
        OR COALESCE(v_last_delivery_state, '') <> '';

    RETURN QUERY
    WITH base AS (
        SELECT
            trip."TripID"::integer AS tripid,
            trip."TripNumber"::text AS tripnumber,
            trip."TripStatus"::text AS tripstatus,
            COALESCE(ord.order_number, '') AS ordernumber,
            COALESCE(tt."Name"::text, '') AS triptype,
            COALESCE(ord.customer_order_no, '') AS customerorderrefno,
            COALESCE(ord.customer_name, '') AS customername,
            COALESCE(ord.carrier_code, '') AS carriercode,
            COALESCE(ord.carrier_name, '') AS carriername,
            COALESCE(ord.carrier_phone, '') AS carrierphone,
            COALESCE(ord.first_driver_code, '') AS firstdrivercode,
            COALESCE(ord.first_driver_name, '') AS firstdrivername,
            COALESCE(ord.custom_first_driver_name, '') AS customfirstdrivername,
            COALESCE(ord.second_driver_code, '') AS seconddrivercode,
            COALESCE(ord.second_driver_name, '') AS seconddrivername,
            COALESCE(ord.custom_second_driver_name, '') AS customseconddrivername,
            COALESCE(ord.truck_code, '') AS truckcode,
            COALESCE(ord.truck_number, '') AS trucknumber,
            COALESCE(ord.custom_truck_number, '') AS customtrucknumber,
            COALESCE(ord.first_trailer_code, '') AS firsttrailercode,
            COALESCE(ord.first_trailer_number, '') AS firsttrailernumber,
            COALESCE(ord.custom_first_trailer_number, '') AS customfirsttrailernumber,
            COALESCE(ord.second_trailer_code, '') AS secondtrailercode,
            COALESCE(ord.second_trailer_number, '') AS secondtrailernumber,
            COALESCE(ord.custom_second_trailer_number, '') AS customsecondtrailernumber,
            to_char(
                trip."FirstPickupDate"
                    + make_interval(
                        mins => (
                            floor(COALESCE(tz_calc.pickup_offset, 0))::integer * 60
                            + ((COALESCE(tz_calc.pickup_offset, 0) - floor(COALESCE(tz_calc.pickup_offset, 0))) * 100)::integer
                        )
                    ),
                v_pg_date_format || ' HH12:MI AM'
            ) AS firstpickupdate,
            COALESCE(pu.pickuplocationname, '') AS pickuplocationname,
            COALESCE(pu.pickupfulladdress, '') AS pickupfulladdress,
            COALESCE(pu.pickupaddressone, '') AS pickupaddressone,
            COALESCE(pu.pickupaddresstwo, '') AS pickupaddresstwo,
            COALESCE(pu.pickupcountry, '') AS pickupcountry,
            COALESCE(pu.pickupcountrycode, '') AS pickupcountrycode,
            COALESCE(pu.pickupstate, '') AS pickupstate,
            COALESCE(pu.pickupstatecode, '') AS pickupstatecode,
            COALESCE(pu.pickupcity, '') AS pickupcity,
            COALESCE(pu.pickuppostalcode, '') AS pickuppostalcode,
            to_char(
                trip."LastDeliveryDate"
                    + make_interval(
                        mins => (
                            floor(COALESCE(tz_calc.delivery_offset, 0))::integer * 60
                            + ((COALESCE(tz_calc.delivery_offset, 0) - floor(COALESCE(tz_calc.delivery_offset, 0))) * 100)::integer
                        )
                    ),
                v_pg_date_format || ' HH12:MI AM'
            ) AS lastdeliverydate,
            COALESCE(dl.deliverylocationname, '') AS deliverylocationname,
            COALESCE(dl.deliveryfulladdress, '') AS deliveryfulladdress,
            COALESCE(dl.deliveryaddressone, '') AS deliveryaddressone,
            COALESCE(dl.deliveryaddresstwo, '') AS deliveryaddresstwo,
            COALESCE(dl.deliverycountry, '') AS deliverycountry,
            COALESCE(dl.deliverycountrycode, '') AS deliverycountrycode,
            COALESCE(dl.deliverystate, '') AS deliverystate,
            COALESCE(dl.deliverystatecode, '') AS deliverystatecode,
            COALESCE(dl.deliverycity, '') AS deliverycity,
            COALESCE(dl.deliverypostalcode, '') AS deliverypostalcode,
            trip."isLinked"::boolean AS islinked,
            trip."CompanyCode"::text AS companycode,
            trip."FirstPickupDate" AS firstpickupdate_raw,
            trip."LastDeliveryDate" AS lastdeliverydate_raw
        FROM "dbo"."TrnTrip" trip
        INNER JOIN "dbo"."MSTCompany" company
            ON trip."CompanyCode" = company."CompanyCode"
        LEFT JOIN "dbo"."MstTripType" tt
            ON tt."TripTypeID" = trip."TripTypeID"
        LEFT JOIN LATERAL (
            SELECT
                v_offset.offset_value AS pickup_offset,
                v_delivery_offset.offset_value AS delivery_offset
            FROM (
                SELECT CASE
                    WHEN COALESCE(v_is_dst, false)
                     AND trip."FirstPickupDate" BETWEEN v_dst_start_date AND v_dst_end_date
                    THEN v_dst_offset
                    ELSE v_tzone_offset
                END AS offset_value
            ) v_offset
            CROSS JOIN (
                SELECT CASE
                    WHEN COALESCE(v_is_dst, false)
                     AND trip."LastDeliveryDate" BETWEEN v_dst_start_date AND v_dst_end_date
                    THEN v_dst_offset
                    ELSE v_tzone_offset
                END AS offset_value
            ) v_delivery_offset
        ) tz_calc ON true
        LEFT JOIN LATERAL (
            SELECT
                v."Name"::text AS pickuplocationname,
                v."FullAddress"::text AS pickupfulladdress,
                v."AddressOne"::text AS pickupaddressone,
                v."AddressTwo"::text AS pickupaddresstwo,
                v."Country"::text AS pickupcountry,
                v."CountryCode"::text AS pickupcountrycode,
                v."StateName"::text AS pickupstate,
                v."StateCode"::text AS pickupstatecode,
                v."City"::text AS pickupcity,
                v."PostalCode"::text AS pickuppostalcode
            FROM "dbo"."vw_LocationDetails" v
            WHERE v."PrimaryInfoCode" = trip."FirstPickupCode"
            LIMIT 1
        ) pu ON true
        LEFT JOIN LATERAL (
            SELECT
                v."Name"::text AS deliverylocationname,
                v."FullAddress"::text AS deliveryfulladdress,
                v."AddressOne"::text AS deliveryaddressone,
                v."AddressTwo"::text AS deliveryaddresstwo,
                v."Country"::text AS deliverycountry,
                v."CountryCode"::text AS deliverycountrycode,
                v."StateName"::text AS deliverystate,
                v."StateCode"::text AS deliverystatecode,
                v."City"::text AS deliverycity,
                v."PostalCode"::text AS deliverypostalcode
            FROM "dbo"."vw_LocationDetails" v
            WHERE v."PrimaryInfoCode" = trip."LastDeliveryCode"
            LIMIT 1
        ) dl ON true
        LEFT JOIN LATERAL (
            SELECT
                (
                    SELECT string_agg(DISTINCT COALESCE(o."OrderNumber"::text, ''), ',')
                    FROM "dbo"."TrnTripOrderItemDetail" oitm
                    INNER JOIN "dbo"."TrnOrder" o
                        ON o."OrderID" = oitm."OrderID"
                    WHERE oitm."TripID" = trip."TripID"
                      AND oitm."IsActive"::integer = 1
                      AND oitm."IsDeleted"::integer = 0
                      AND o."IsActive"::integer = 1
                      AND o."IsDeleted"::integer = 0
                ) AS order_number,
                (
                    SELECT string_agg(DISTINCT COALESCE(o."CustomerOrderNo"::text, ''), ',')
                    FROM "dbo"."TrnTripOrderItemDetail" oitm
                    INNER JOIN "dbo"."TrnOrder" o
                        ON o."OrderID" = oitm."OrderID"
                    WHERE oitm."TripID" = trip."TripID"
                      AND oitm."IsActive"::integer = 1
                      AND oitm."IsDeleted"::integer = 0
                      AND o."IsActive"::integer = 1
                      AND o."IsDeleted"::integer = 0
                ) AS customer_order_no,
                (
                    SELECT string_agg(DISTINCT COALESCE(c."Name"::text, ''), ',')
                    FROM "dbo"."TrnTripOrderItemDetail" oitm
                    INNER JOIN "dbo"."TrnOrder" o
                        ON o."OrderID" = oitm."OrderID"
                    INNER JOIN "dbo"."MstPrimaryCCLInfo" c
                        ON c."PrimaryInfoCode" = o."CustomerCode"
                    WHERE oitm."TripID" = trip."TripID"
                      AND oitm."IsActive"::integer = 1
                      AND oitm."IsDeleted"::integer = 0
                ) AS customer_name,
                (
                    SELECT string_agg(DISTINCT COALESCE(ta."RefCode"::text, ''), ',')
                    FROM "dbo"."TrnTripAssets" ta
                    WHERE ta."TripID" = trip."TripID"
                      AND ta."RefType" = 'PRI'
                      AND ta."PreferenceSeq" = 1
                      AND ta."IsActive"::integer = 1
                      AND ta."IsDeleted"::integer = 0
                ) AS carrier_code,
                (
                    SELECT string_agg(DISTINCT COALESCE(c."Name"::text, ''), ',')
                    FROM "dbo"."MstPrimaryCCLInfo" c
                    INNER JOIN (
                        SELECT ta."RefCode"
                        FROM "dbo"."TrnTripAssets" ta
                        WHERE ta."TripID" = trip."TripID"
                          AND ta."RefType" = 'PRI'
                          AND ta."PreferenceSeq" = 1
                          AND ta."IsActive"::integer = 1
                          AND ta."IsDeleted"::integer = 0
                    ) t
                        ON c."PrimaryInfoCode" = t."RefCode"
                ) AS carrier_name,
                (
                    SELECT string_agg(DISTINCT COALESCE(c."Phone"::text, ''), ',')
                    FROM "dbo"."MstPrimaryCCLInfo" c
                    INNER JOIN (
                        SELECT ta."RefCode"
                        FROM "dbo"."TrnTripAssets" ta
                        WHERE ta."TripID" = trip."TripID"
                          AND ta."RefType" = 'PRI'
                          AND ta."PreferenceSeq" = 1
                          AND ta."IsActive"::integer = 1
                          AND ta."IsDeleted"::integer = 0
                    ) t
                        ON c."PrimaryInfoCode" = t."RefCode"
                ) AS carrier_phone,
                (
                    SELECT string_agg(DISTINCT COALESCE(ta."RefCode"::text, ''), ',')
                    FROM "dbo"."TrnTripAssets" ta
                    WHERE ta."TripID" = trip."TripID"
                      AND ta."RefType" = 'DRV'
                      AND ta."PreferenceSeq" = 1
                      AND ta."IsCustom"::integer = 0
                      AND ta."IsActive"::integer = 1
                      AND ta."IsDeleted"::integer = 0
                ) AS first_driver_code,
                (
                    SELECT string_agg(DISTINCT COALESCE(md."FirstName"::text || ' ' || md."LastName"::text, ''), ',')
                    FROM "dbo"."MstDriver" md
                    WHERE md."DriverCode" = (
                        SELECT ta."RefCode"
                        FROM "dbo"."TrnTripAssets" ta
                        WHERE ta."TripID" = trip."TripID"
                          AND ta."RefType" = 'DRV'
                          AND ta."PreferenceSeq" = 1
                          AND ta."IsCustom"::integer = 0
                          AND ta."IsActive"::integer = 1
                          AND ta."IsDeleted"::integer = 0
                        LIMIT 1
                    )
                ) AS first_driver_name,
                (
                    SELECT string_agg(DISTINCT COALESCE(ta."RefCode"::text, ''), ',')
                    FROM "dbo"."TrnTripAssets" ta
                    WHERE ta."TripID" = trip."TripID"
                      AND ta."RefType" = 'DRV'
                      AND ta."PreferenceSeq" = 1
                      AND ta."IsCustom"::integer = 1
                      AND ta."IsActive"::integer = 1
                      AND ta."IsDeleted"::integer = 0
                ) AS custom_first_driver_name,
                (
                    SELECT string_agg(DISTINCT COALESCE(ta."RefCode"::text, ''), ',')
                    FROM "dbo"."TrnTripAssets" ta
                    WHERE ta."TripID" = trip."TripID"
                      AND ta."RefType" = 'DRV'
                      AND ta."PreferenceSeq" = 2
                      AND ta."IsCustom"::integer = 0
                      AND ta."IsActive"::integer = 1
                      AND ta."IsDeleted"::integer = 0
                ) AS second_driver_code,
                (
                    SELECT string_agg(DISTINCT COALESCE(md."FirstName"::text || ' ' || md."LastName"::text, ''), ',')
                    FROM "dbo"."MstDriver" md
                    WHERE md."DriverCode" = (
                        SELECT ta."RefCode"
                        FROM "dbo"."TrnTripAssets" ta
                        WHERE ta."TripID" = trip."TripID"
                          AND ta."RefType" = 'DRV'
                          AND ta."PreferenceSeq" = 2
                          AND ta."IsCustom"::integer = 0
                          AND ta."IsActive"::integer = 1
                          AND ta."IsDeleted"::integer = 0
                        LIMIT 1
                    )
                ) AS second_driver_name,
                (
                    SELECT string_agg(DISTINCT COALESCE(ta."RefCode"::text, ''), ',')
                    FROM "dbo"."TrnTripAssets" ta
                    WHERE ta."TripID" = trip."TripID"
                      AND ta."RefType" = 'DRV'
                      AND ta."PreferenceSeq" = 2
                      AND ta."IsCustom"::integer = 1
                      AND ta."IsActive"::integer = 1
                      AND ta."IsDeleted"::integer = 0
                ) AS custom_second_driver_name,
                (
                    SELECT string_agg(DISTINCT COALESCE(ta."RefCode"::text, ''), ',')
                    FROM "dbo"."TrnTripAssets" ta
                    WHERE ta."TripID" = trip."TripID"
                      AND ta."RefType" = 'TRK'
                      AND ta."PreferenceSeq" = 1
                      AND ta."IsCustom"::integer = 0
                      AND ta."IsActive"::integer = 1
                      AND ta."IsDeleted"::integer = 0
                ) AS truck_code,
                (
                    SELECT string_agg(DISTINCT COALESCE(mt."TruckNumber"::text, ''), ',')
                    FROM "dbo"."MstTruck" mt
                    WHERE mt."TruckCode" = (
                        SELECT ta."RefCode"
                        FROM "dbo"."TrnTripAssets" ta
                        WHERE ta."TripID" = trip."TripID"
                          AND ta."RefType" = 'TRK'
                          AND ta."PreferenceSeq" = 1
                          AND ta."IsCustom"::integer = 0
                          AND ta."IsActive"::integer = 1
                          AND ta."IsDeleted"::integer = 0
                        LIMIT 1
                    )
                ) AS truck_number,
                (
                    SELECT string_agg(DISTINCT COALESCE(ta."RefCode"::text, ''), ',')
                    FROM "dbo"."TrnTripAssets" ta
                    WHERE ta."TripID" = trip."TripID"
                      AND ta."RefType" = 'TRK'
                      AND ta."PreferenceSeq" = 1
                      AND ta."IsCustom"::integer = 1
                      AND ta."IsActive"::integer = 1
                      AND ta."IsDeleted"::integer = 0
                ) AS custom_truck_number,
                (
                    SELECT string_agg(DISTINCT COALESCE(ta."RefCode"::text, ''), ',')
                    FROM "dbo"."TrnTripAssets" ta
                    WHERE ta."TripID" = trip."TripID"
                      AND ta."RefType" = 'TRL'
                      AND ta."PreferenceSeq" = 1
                      AND ta."IsCustom"::integer = 0
                      AND ta."IsActive"::integer = 1
                      AND ta."IsDeleted"::integer = 0
                ) AS first_trailer_code,
                (
                    SELECT string_agg(
                        DISTINCT COALESCE(
                            CASE
                                WHEN EXISTS (
                                    SELECT 1
                                    FROM "dbo"."TrnTripAssets" ta1
                                    WHERE ta1."TripID" = trip."TripID"
                                      AND ta1."PreferenceSeq" = 1
                                      AND ta1."RefType" = 'TRL'
                                      AND ta1."IsCustom"::integer = 1
                                )
                                THEN ta."RefCode"::text
                                ELSE mt."TrailerNumber"::text
                            END,
                            ''
                        ),
                        ','
                    )
                    FROM "dbo"."TrnTripAssets" ta
                    LEFT JOIN "dbo"."MstTrailer" mt
                        ON mt."TrailerCode" = ta."RefCode"
                    WHERE ta."TripID" = trip."TripID"
                      AND ta."PreferenceSeq" = 1
                      AND ta."RefType" = 'TRL'
                      AND ta."IsActive"::integer = 1
                      AND ta."IsDeleted"::integer = 0
                      AND (
                          ta."IsCustom"::integer IN (0, 1)
                          OR EXISTS (
                              SELECT 1
                              FROM "dbo"."TrnTripAssets" ta1
                              WHERE ta1."TripID" = trip."TripID"
                                AND ta1."PreferenceSeq" = 1
                                AND ta1."RefType" = 'TRL'
                                AND ta1."IsCustom"::integer = 1
                          )
                      )
                ) AS first_trailer_number,
                (
                    SELECT string_agg(DISTINCT COALESCE(ta."RefCode"::text, ''), ',')
                    FROM "dbo"."TrnTripAssets" ta
                    WHERE ta."TripID" = trip."TripID"
                      AND ta."RefType" = 'TRL'
                      AND ta."PreferenceSeq" = 1
                      AND ta."IsCustom"::integer = 1
                      AND ta."IsActive"::integer = 1
                      AND ta."IsDeleted"::integer = 0
                ) AS custom_first_trailer_number,
                (
                    SELECT string_agg(DISTINCT COALESCE(ta."RefCode"::text, ''), ',')
                    FROM "dbo"."TrnTripAssets" ta
                    WHERE ta."TripID" = trip."TripID"
                      AND ta."RefType" = 'TRL'
                      AND ta."PreferenceSeq" = 2
                      AND ta."IsCustom"::integer = 0
                      AND ta."IsActive"::integer = 1
                      AND ta."IsDeleted"::integer = 0
                ) AS second_trailer_code,
                (
                    SELECT string_agg(
                        DISTINCT COALESCE(
                            CASE
                                WHEN EXISTS (
                                    SELECT 1
                                    FROM "dbo"."TrnTripAssets" ta1
                                    WHERE ta1."TripID" = trip."TripID"
                                      AND ta1."PreferenceSeq" = 2
                                      AND ta1."RefType" = 'TRL'
                                      AND ta1."IsCustom"::integer = 1
                                )
                                THEN ta."RefCode"::text
                                ELSE mt."TrailerNumber"::text
                            END,
                            ''
                        ),
                        ','
                    )
                    FROM "dbo"."TrnTripAssets" ta
                    LEFT JOIN "dbo"."MstTrailer" mt
                        ON mt."TrailerCode" = ta."RefCode"
                    WHERE ta."TripID" = trip."TripID"
                      AND ta."PreferenceSeq" = 2
                      AND ta."RefType" = 'TRL'
                      AND ta."IsActive"::integer = 1
                      AND ta."IsDeleted"::integer = 0
                      AND (
                          ta."IsCustom"::integer IN (0, 1)
                          OR EXISTS (
                              SELECT 1
                              FROM "dbo"."TrnTripAssets" ta1
                              WHERE ta1."TripID" = trip."TripID"
                                AND ta1."PreferenceSeq" = 2
                                AND ta1."RefType" = 'TRL'
                                AND ta1."IsCustom"::integer = 1
                          )
                      )
                ) AS second_trailer_number,
                (
                    SELECT string_agg(DISTINCT COALESCE(ta."RefCode"::text, ''), ',')
                    FROM "dbo"."TrnTripAssets" ta
                    WHERE ta."TripID" = trip."TripID"
                      AND ta."RefType" = 'TRL'
                      AND ta."PreferenceSeq" = 2
                      AND ta."IsCustom"::integer = 1
                      AND ta."IsActive"::integer = 1
                      AND ta."IsDeleted"::integer = 0
                ) AS custom_second_trailer_number
        ) ord ON true
        WHERE trip."TripStatus" <> 'Delivered'
          AND trip."IsActive"::integer = 1
          AND trip."IsDeleted"::integer = 0
          AND COALESCE(trip."FirstPickupCode"::text, '') <> ''
          AND COALESCE(trip."LastDeliveryCode"::text, '') <> ''
          AND trip."FirstPickupDate" IS NOT NULL
          AND trip."LastDeliveryDate" IS NOT NULL
          AND trip."TripID" <> p_tripid
          AND (
              (v_trip_type = 'Regular' AND trip."TripTypeID" = 1)
              OR (v_trip_type IS DISTINCT FROM 'Regular' AND trip."TripTypeID" = 2)
          )
          AND (
              COALESCE(v_company_code, '') = ''
              OR trip."CompanyCode" = v_company_code
          )
    ),
    recommended AS (
        SELECT 'Recommended'::text AS sortby, b.*
        FROM base b
        WHERE NOT v_has_recommended_criteria
           OR b.pickupcity = v_first_pickup_city
           OR b.pickupstatecode = v_first_pickup_state
           OR b.deliverycity = v_last_delivery_city
           OR b.deliverystatecode = v_last_delivery_state
    ),
    other_rows AS (
        SELECT 'ZOther'::text AS sortby, b.*
        FROM base b
        WHERE NOT EXISTS (
            SELECT 1
            FROM recommended r
            WHERE r.tripid = b.tripid
        )
    ),
    combined AS (
        SELECT * FROM recommended
        UNION ALL
        SELECT * FROM other_rows
    )
    SELECT
        c.sortby,
        c.tripid,
        c.tripnumber,
        c.tripstatus,
        c.ordernumber,
        c.triptype,
        c.customerorderrefno,
        c.customername,
        c.carriercode,
        c.carriername,
        c.carrierphone,
        c.firstdrivercode,
        c.firstdrivername,
        c.customfirstdrivername,
        c.seconddrivercode,
        c.seconddrivername,
        c.customseconddrivername,
        c.truckcode,
        c.trucknumber,
        c.customtrucknumber,
        c.firsttrailercode,
        c.firsttrailernumber,
        c.customfirsttrailernumber,
        c.secondtrailercode,
        c.secondtrailernumber,
        c.customsecondtrailernumber,
        c.firstpickupdate,
        c.pickuplocationname,
        c.pickupfulladdress,
        c.pickupaddressone,
        c.pickupaddresstwo,
        c.pickupcountry,
        c.pickupcountrycode,
        c.pickupstate,
        c.pickupstatecode,
        c.pickupcity,
        c.pickuppostalcode,
        c.lastdeliverydate,
        c.deliverylocationname,
        c.deliveryfulladdress,
        c.deliveryaddressone,
        c.deliveryaddresstwo,
        c.deliverycountry,
        c.deliverycountrycode,
        c.deliverystate,
        c.deliverystatecode,
        c.deliverycity,
        c.deliverypostalcode,
        c.islinked,
        c.companycode
    FROM combined c
    WHERE (
            p_daysdifference IS NULL
            OR p_daysdifference <= 0
            OR (
                c.firstpickupdate_raw::date >= current_date - p_daysdifference
                AND c.lastdeliverydate_raw::date <= current_date + p_daysdifference
            )
        )
      AND (
            v_truck_number IS NULL
            OR v_truck_number = ''
            OR c.trucknumber = v_truck_number
            OR c.trucknumber IS NULL
            OR c.trucknumber = ''
        )
      AND (
            v_driver_name IS NULL
            OR v_driver_name = ''
            OR c.firstdrivername = v_driver_name
            OR c.customfirstdrivername = v_driver_name
            OR c.seconddrivername = v_driver_name
            OR c.customseconddrivername = v_driver_name
            OR c.firstdrivername IS NULL
            OR c.firstdrivername = ''
            OR c.seconddrivername IS NULL
            OR c.seconddrivername = ''
        )
      AND (
            v_driver2_name IS NULL
            OR v_driver2_name = ''
            OR c.firstdrivername = v_driver2_name
            OR c.customfirstdrivername = v_driver2_name
            OR c.seconddrivername = v_driver2_name
            OR c.customseconddrivername = v_driver2_name
            OR c.firstdrivername IS NULL
            OR c.firstdrivername = ''
            OR c.seconddrivername IS NULL
            OR c.seconddrivername = ''
        )
      AND (
            p_pickupcity IS NULL
            OR p_pickupcity = ''
            OR c.pickupcity ILIKE '%' || p_pickupcity || '%'
        )
      AND (
            p_deliverycity IS NULL
            OR p_deliverycity = ''
            OR c.deliverycity ILIKE '%' || p_deliverycity || '%'
        )
      AND (
            p_pickupstate IS NULL
            OR p_pickupstate = ''
            OR c.pickupstatecode ILIKE '%' || p_pickupstate || '%'
            OR c.pickupstate ILIKE '%' || p_pickupstate || '%'
        )
      AND (
            p_deliverystate IS NULL
            OR p_deliverystate = ''
            OR c.deliverystatecode ILIKE '%' || p_deliverystate || '%'
            OR c.deliverystate ILIKE '%' || p_deliverystate || '%'
        )
      AND (
            p_pickupcountry IS NULL
            OR p_pickupcountry = ''
            OR c.pickupcountrycode = p_pickupcountry
        )
      AND (
            p_deliverycountry IS NULL
            OR p_deliverycountry = ''
            OR c.deliverycountrycode = p_deliverycountry
        )
      AND (
            p_ordernumber IS NULL
            OR p_ordernumber = ''
            OR c.ordernumber ILIKE '%' || p_ordernumber || '%'
        )
      AND (
            p_customername IS NULL
            OR p_customername = ''
            OR c.customername ILIKE '%' || p_customername || '%'
        )
      AND (
            v_trip_type IS NULL
            OR v_trip_type = 'Regular'
            OR c.carriercode = COALESCE(v_carrier_code, '')
            OR c.carriercode = ''
        );
END;
$$;
