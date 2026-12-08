CREATE OR REPLACE FUNCTION pkg_pge.update_properties_batch(
    p_updates text,
    p_username character varying DEFAULT 'system'::character varying)
    RETURNS integer
    LANGUAGE 'plpgsql'
    COST 100
    VOLATILE SECURITY DEFINER PARALLEL UNSAFE
    SET search_path=rightsflow
AS $BODY$

DECLARE
    c_Oip        CONSTANT integer := 3;
    v_updates    jsonb;
    v_count      integer := 0;
    v_null_count integer := 0;
    v_rec        record;
    v_errors     text;
BEGIN
    -- ── 1. Парсинг и валидация JSON ────────────────────────────────────────
    BEGIN
        v_updates := p_updates::jsonb;
    EXCEPTION
        WHEN invalid_text_representation THEN
            RAISE EXCEPTION 'Некорректный JSON в параметре p_updates: %', p_updates
                USING ERRCODE = '22022';
    END;

    IF jsonb_typeof(v_updates) != 'array' THEN
        RAISE EXCEPTION 'p_updates должен быть JSON массивом'
            USING ERRCODE = '22023';
    END IF;

    -- ── 2. Разворачиваем входной массив во временную таблицу ──────────────
    DROP TABLE IF EXISTS tmp_batch_input;
    CREATE TEMP TABLE tmp_batch_input (
                                          code_pg   varchar,
                                          id_entity bigint,
                                          property  varchar,
                                          value     varchar
    ) ON COMMIT DROP;

    INSERT INTO tmp_batch_input (code_pg, id_entity, property, value)
    SELECT
        elem->>'code_pg',
        (elem->>'id_entity')::bigint,
        elem->>'property',
        elem->>'value'
    FROM jsonb_array_elements(v_updates) AS elem;

    -- ── 3. Разрешаем property → id_property ───────────────────────────────
    DROP TABLE IF EXISTS tmp_batch_resolved;
    CREATE TEMP TABLE tmp_batch_resolved (
                                             code_pg     varchar,
                                             id_entity   bigint,
                                             property    varchar,   -- исходный идентификатор для сообщений об ошибках
                                             id_property integer,
                                             value       varchar
    ) ON COMMIT DROP;

    INSERT INTO tmp_batch_resolved (code_pg, id_entity, property, id_property, value)
    SELECT
        b.code_pg,
        b.id_entity,
        b.property,
        CASE
            WHEN b.property ~ '^\d+$' THEN b.property::integer
            ELSE p.id
            END AS id_property,
        b.value
    FROM tmp_batch_input b
             LEFT JOIN lov_pge_property p
                       ON p.code = b.property
                           AND b.property !~ '^\d+$';

    -- Проверяем что все property разрешились
    SELECT string_agg(
                   format('code_pg=%s, entity=%s, property=%s',
                          br.code_pg, br.id_entity, br.property),
                   '; '
           )
    INTO v_errors
    FROM tmp_batch_resolved br
    WHERE br.id_property IS NULL;

    IF v_errors IS NOT NULL THEN
        RAISE EXCEPTION 'Свойства не найдены в lov_pge_property: %', v_errors
            USING ERRCODE = '20151';
    END IF;

    -- ── 4. Определяем слои для каждой сущности по каждому code_pg ─────────
    --      layer_sel_query содержит $1 (id_entity) — заменяем текстово на
    --      e.id_entity и выполняем через LATERAL: один EXECUTE на code_pg,
    --      а не на каждую сущность
    DROP TABLE IF EXISTS tmp_batch_layers;
    CREATE TEMP TABLE tmp_batch_layers (
                                           code_pg   varchar,
                                           id_entity bigint,
                                           id_pgl    integer
    ) ON COMMIT DROP;

    FOR v_rec IN
        SELECT DISTINCT pg.code, pg.layer_sel_query
        FROM tmp_batch_resolved br
                 JOIN lov_pge_property_group pg ON pg.code = br.code_pg
        LOOP
            EXECUTE format(
                    'INSERT INTO tmp_batch_layers (code_pg, id_entity, id_pgl)
                     SELECT %L, e.id_entity, l.id
                     FROM unnest($1::bigint[]) AS e(id_entity)
                     CROSS JOIN LATERAL (%s) AS computed(sel_val)
                     JOIN lov_pge_pg_layer l
                          ON l.sel_value::varchar[] && computed.sel_val::varchar[]
                     JOIN lov_pge_property_group pg ON pg.id = l.id_pg
                     WHERE pg.code = %L',
                    v_rec.code,
                    replace(v_rec.layer_sel_query, '$1', 'e.id_entity'),
                    v_rec.code
                    ) USING (
                SELECT array_agg(DISTINCT id_entity)
                FROM tmp_batch_resolved
                WHERE code_pg = v_rec.code
            );
        END LOOP;

    CREATE INDEX ON tmp_batch_layers (code_pg, id_entity);
    CREATE INDEX ON tmp_batch_layers (id_pgl);

    -- ── 5a. Валидация формата single-select ───────────────────────────────
    SELECT string_agg(
                   format('property=%s, entity=%s, value=%s, expected=%s',
                          br.property, br.id_entity, br.value, pgld.property_format),
                   '; ' ORDER BY br.property
           )
    INTO v_errors
    FROM tmp_batch_resolved br
             JOIN tmp_batch_layers bl   ON bl.id_entity = br.id_entity AND bl.code_pg = br.code_pg
             JOIN lov_pge_pgl_dtl  pgld ON pgld.id_pgl = bl.id_pgl AND pgld.id_property = br.id_property
             JOIN lov_pge_property  p   ON p.id = br.id_property
             JOIN lov_pge_prop_type pt  ON pt.id = p.id_prop_type
    WHERE NOT pt.use_multi_select
      AND br.value IS NOT NULL
      AND pgld.property_format IS NOT NULL
      AND NOT (br.value ~* pgld.property_format);

    IF v_errors IS NOT NULL THEN
        RAISE EXCEPTION 'Значения не соответствуют формату: %', v_errors
            USING ERRCODE = '20152';
    END IF;

    -- ── 5b. Валидация формата multi-select ───────────────────────────────
    SELECT string_agg(
                   format('property=%s, entity=%s, value=%s, expected=%s',
                          br.property, br.id_entity, br.value, pgld.property_format),
                   '; ' ORDER BY br.property
           )
    INTO v_errors
    FROM tmp_batch_resolved br
             JOIN tmp_batch_layers bl   ON bl.id_entity = br.id_entity AND bl.code_pg = br.code_pg
             JOIN lov_pge_pgl_dtl  pgld ON pgld.id_pgl = bl.id_pgl AND pgld.id_property = br.id_property
             JOIN lov_pge_property  p   ON p.id = br.id_property
             JOIN lov_pge_prop_type pt  ON pt.id = p.id_prop_type
    WHERE pt.id_obj IS NOT NULL
      AND pt.use_multi_select
      AND br.value IS NOT NULL
      AND pgld.property_format IS NOT NULL
      AND NOT (CASE WHEN br.value ~* '^[0-9]+(,[0-9]+)*$'
                    THEN ('{' || br.value || '}')
                    ELSE br.value
               END ~* pgld.property_format);

    IF v_errors IS NOT NULL THEN
        RAISE EXCEPTION 'Значения мультивыбора не соответствуют формату: %', v_errors
            USING ERRCODE = '20152';
    END IF;

    -- ── 6. Загружаем справочники для свойств типа "Справочник" ────────────
    DROP TABLE IF EXISTS tmp_batch_catalogs;
    CREATE TEMP TABLE tmp_batch_catalogs (
                                             id_obj integer,
                                             id     integer
    ) ON COMMIT DROP;

    FOR v_rec IN
        SELECT DISTINCT pt.id_obj, lo.table_name, lo.where_filter
        FROM tmp_batch_resolved br
                 JOIN tmp_batch_layers bl   ON bl.id_entity = br.id_entity AND bl.code_pg = br.code_pg
                 JOIN lov_pge_pgl_dtl  pgld ON pgld.id_pgl = bl.id_pgl AND pgld.id_property = br.id_property
                 JOIN lov_pge_property p    ON p.id = br.id_property
                 JOIN lov_pge_prop_type pt  ON pt.id = p.id_prop_type
                 JOIN lov_object        lo  ON lo.id = pt.id_obj
        WHERE pt.id_obj IS NOT NULL
          AND br.value IS NOT NULL
        LOOP
            EXECUTE format(
                    'INSERT INTO tmp_batch_catalogs (id_obj, id)
                     SELECT %s, id FROM %s %s',
                    v_rec.id_obj,
                    v_rec.table_name,
                    CASE WHEN v_rec.where_filter IS NOT NULL
                             THEN 'WHERE ' || v_rec.where_filter
                         ELSE '' END
                    );
        END LOOP;

    CREATE INDEX ON tmp_batch_catalogs (id_obj, id);

    -- ── 7а. Валидация single-select ────────────────────────────────────────
    SELECT string_agg(
                   format('property=%s, entity=%s, value=%s',
                          br.property, br.id_entity, br.value),
                   '; '
           )
    INTO v_errors
    FROM tmp_batch_resolved br
             JOIN tmp_batch_layers  bl   ON bl.id_entity = br.id_entity AND bl.code_pg = br.code_pg
             JOIN lov_pge_pgl_dtl   pgld ON pgld.id_pgl = bl.id_pgl AND pgld.id_property = br.id_property
             JOIN lov_pge_property  p    ON p.id = br.id_property
             JOIN lov_pge_prop_type pt   ON pt.id = p.id_prop_type
    WHERE pt.id_obj IS NOT NULL
      AND NOT pt.use_multi_select
      AND br.value IS NOT NULL
      AND br.value ~ '^\d+$'
      AND NOT EXISTS (
        SELECT 1 FROM tmp_batch_catalogs tc
        WHERE tc.id_obj = pt.id_obj
          AND tc.id     = br.value::integer
    );

    IF v_errors IS NOT NULL THEN
        RAISE EXCEPTION 'Значения отсутствуют в справочнике: %', v_errors
            USING ERRCODE = '20154';
    END IF;

    -- ── 7б. Валидация multi-select ─────────────────────────────────────────
    SELECT string_agg(
                   format('property=%s, entity=%s, missing_id=%s',
                          br.property, br.id_entity, val.id),
                   '; '
           )
    INTO v_errors
    FROM tmp_batch_resolved br
             JOIN tmp_batch_layers  bl   ON bl.id_entity = br.id_entity AND bl.code_pg = br.code_pg
             JOIN lov_pge_pgl_dtl   pgld ON pgld.id_pgl = bl.id_pgl AND pgld.id_property = br.id_property
             JOIN lov_pge_property  p    ON p.id = br.id_property
             JOIN lov_pge_prop_type pt   ON pt.id = p.id_prop_type
             CROSS JOIN LATERAL unnest(
            CASE
                WHEN br.value ~* '^[0-9]+(,[0-9]+)*$'
                    THEN ('{' || br.value || '}')::integer[]
                ELSE br.value::integer[]
                END
                                ) AS val(id)
    WHERE pt.id_obj IS NOT NULL
      AND pt.use_multi_select
      AND br.value IS NOT NULL
      AND NOT EXISTS (
        SELECT 1 FROM tmp_batch_catalogs tc
        WHERE tc.id_obj = pt.id_obj
          AND tc.id     = val.id
    );

    IF v_errors IS NOT NULL THEN
        RAISE EXCEPTION 'Элементы мультивыбора отсутствуют в справочнике: %', v_errors
            USING ERRCODE = '20154';
    END IF;

    -- ── 8. UPSERT одной операцией ──────────────────────────────────────────
    WITH upserted AS (
        INSERT INTO pge_props (id_pgl, id_property, id_entity, property_value, created_by)
            SELECT
                bl.id_pgl,
                br.id_property,
                br.id_entity,
                CASE
                    WHEN pt.use_multi_select
                        AND pt.id_obj IS NOT NULL
                        AND br.value ~* '^[0-9]+(,[0-9]+)*$'
                        THEN '{' || br.value || '}'
                    ELSE br.value
                    END AS property_value,
                p_username
            FROM tmp_batch_resolved br
                     JOIN tmp_batch_layers  bl   ON bl.id_entity = br.id_entity AND bl.code_pg = br.code_pg
                     JOIN lov_pge_pgl_dtl   pgld ON pgld.id_pgl = bl.id_pgl AND pgld.id_property = br.id_property
                     JOIN lov_pge_property  p    ON p.id = br.id_property
                     JOIN lov_pge_prop_type pt   ON pt.id = p.id_prop_type
            WHERE br.value IS NOT NULL
            ON CONFLICT (id_pgl, id_property, id_entity)
                DO UPDATE SET
                    property_value = EXCLUDED.property_value,
                    updated_by     = p_username,
                    updated_at     = CURRENT_TIMESTAMP
            RETURNING id, id_entity, id_pgl, (xmax = 0) AS is_insert
    ),
         oip_inserts AS (
             INSERT INTO pge_props_oip (id, id_oip)
                 SELECT u.id, u.id_entity
                 FROM upserted u
                          JOIN tmp_batch_layers  bl  ON bl.id_pgl = u.id_pgl AND bl.id_entity = u.id_entity
                          JOIN lov_pge_pg_to_obj pgo ON pgo.code_pg = bl.code_pg
                 WHERE u.is_insert
                   AND pgo.id_obj = c_Oip
                 ON CONFLICT DO NOTHING
                 RETURNING 1
         )
    SELECT count(*) INTO v_count FROM upserted;

    -- ── 9. Обнуление NULL-значений ─────────────────────────────────────────
    UPDATE pge_props pp
    SET property_value = NULL,
        updated_by     = p_username,
        updated_at     = CURRENT_TIMESTAMP
    FROM tmp_batch_resolved br
             JOIN tmp_batch_layers bl ON bl.id_entity = br.id_entity AND bl.code_pg = br.code_pg
    WHERE pp.id_pgl      = bl.id_pgl
      AND pp.id_property = br.id_property
      AND pp.id_entity   = br.id_entity
      AND br.value IS NULL;

    GET DIAGNOSTICS v_null_count = ROW_COUNT;

    RETURN v_count + v_null_count;
END;
$BODY$;

CREATE OR REPLACE FUNCTION pkg_acl.sync_klf_oip(
    p_id integer,
    p_guid character varying,
    p_id_oip_super_type integer,
    p_id_oip_type integer,
    p_name character varying,
    p_native_name character varying,
    p_full_name character varying,
    p_release_year character varying,
    p_part_num integer,
    p_part_count integer,
    p_duration character varying,
    p_description text,
    p_id_age_marker integer,
    p_has_children boolean,
    p_has_parent boolean,
    p_children_count integer,
    p_root_id integer,
    p_drop_flag boolean)
    RETURNS integer
    LANGUAGE 'plpgsql'
    COST 100
    VOLATILE SECURITY DEFINER PARALLEL UNSAFE
    SET search_path=rightsflow
AS $BODY$

declare
    v_id integer;
begin
    if p_drop_flag then
        v_id := -1;
        delete from klf_oip_hierarchy where id_oip = p_id or id_parent = p_id;
        delete from pge_props_oip where id_oip = p_id;
        delete from klf_oip where id = p_id;
    else
        insert into klf_oip (id, guid, id_oip_super_type, id_oip_type, name, native_name, full_name, release_year, part_num,
                             part_count, duration, description, has_children, has_parent, children_count, root_id, created_by )
        values (p_id, p_guid, p_id_oip_super_type, p_id_oip_type, p_name, p_native_name,
                p_full_name, p_release_year, p_part_num, p_part_count, nullif(p_duration,'')::interval,
                p_description, p_has_children, p_has_parent, p_children_count,
                p_root_id, 'system')
        on conflict (id) do update set
                                       guid = excluded.guid,
                                       id_oip_super_type = excluded.id_oip_super_type,
                                       id_oip_type = excluded.id_oip_type,
                                       name = excluded.name,
                                       native_name = excluded.native_name,
                                       full_name = excluded.full_name,
                                       release_year = excluded.release_year,
                                       part_num = excluded.part_num,
                                       part_count = excluded.part_count,
                                       duration = excluded.duration,
                                       description = excluded.description,
                                       has_children = excluded.has_children,
                                       has_parent = excluded.has_parent,
                                       children_count = excluded.children_count,
                                       root_id = excluded.root_id,
                                       updated_by = 'system',
                                       updated_at = current_timestamp
        returning id into v_id;

        if p_id_age_marker is not null then
            perform pkg_acl.update_age_marker_property(
                    p_id_entity => p_id,
                    p_value => p_id_age_marker::text,
                    p_username => 'system'
                    );
        end if;

    end if;
    return v_id;
end;
$BODY$;

CREATE OR REPLACE FUNCTION pkg_acl.sync_klf_feature_plain(
    p_id integer,
    p_id_feature_category integer,
    p_name character varying,
    p_drop_flag boolean)
    RETURNS integer
    LANGUAGE 'plpgsql'
    COST 100
    VOLATILE SECURITY DEFINER PARALLEL UNSAFE
    SET search_path=rightsflow
AS $BODY$
declare
    v_id integer;
begin
    if p_drop_flag then
        v_id := -1;
        delete from klf_feature_tree where id_feature_plain = p_id;
        delete from klf_feature_plain where id = p_id;
    else
        insert into klf_feature_plain (id, id_feature_category, name, created_by)
        values (p_id, p_id_feature_category, p_name, 'system')
        on conflict (id) do update set
                                       id_feature_category = excluded.id_feature_category,
                                       name = excluded.name,
                                       updated_by = 'system',
                                       updated_at = current_timestamp
        returning id into v_id;
    end if;
    return v_id;
end;
$BODY$;

ALTER TABLE KLF_OIP
    ADD COLUMN IF NOT EXISTS acl_sync boolean NOT NULL DEFAULT true;
ALTER TABLE KLF_OIP_HIERARCHY
    ADD COLUMN IF NOT EXISTS acl_sync boolean NOT NULL DEFAULT true;

INSERT INTO LOV_OIP_TYPE (ID, ID_OIP_SUPER_TYPE, NAME)
VALUES (1000, 1, 'Каталог') ON CONFLICT (ID) DO NOTHING;

CREATE OR REPLACE FUNCTION rightsflow.ins_klf_oip_hierarchy(
    p_id_parent integer,
    p_id_oip integer,
    p_created_by character varying)
    RETURNS integer
    LANGUAGE 'plpgsql'
    COST 100
    VOLATILE PARALLEL UNSAFE
AS $BODY$
DECLARE
    v_cnt INTEGER;
    r_result INTEGER;
BEGIN
    -- Проверка: если p_id_parent IS NULL, то выдаём ошибку
    if p_id_parent is null then
        raise exception 'Родитель не может быть NULL для ОИС [id_oip = %]', p_id_oip
            using errcode = 20103;
    end if;

    -- Проверка: нельзя добавить элемент, который встречается в цепочке родителей текущего родителя элемента
    with recursive oip_tree(id_parent, id_oip, level) as (
        select id_parent, id_oip, 1 as level from klf_oip_hierarchy
        where id_oip = p_id_parent
        union
        select r.id_parent, r.id_oip, s.level+1 as level from klf_oip_hierarchy r, oip_tree s
        where s.id_parent = r.id_oip and s.level < 20
    )
    select count(*) into v_cnt from oip_tree
    where id_parent = p_id_oip or id_oip = p_id_oip;

    -- Если узел с таким id_oip уже есть в цепочке родителей — это цикл
    if v_cnt > 0  or p_id_oip = p_id_parent then
        raise exception 'Цикл в дереве ОИС: узел с id_oip = % уже находится в цепочке родителей', p_id_oip
            using errcode = 20101;
    end if;

    -- Если проверка пройдена — вставляем
    select id into r_result from klf_oip_hierarchy
    where id_parent = p_id_parent and id_oip = p_id_oip;
    if r_result is null then
        insert into klf_oip_hierarchy (id_parent, id_oip, created_by, acl_sync)
        values (p_id_parent, p_id_oip, p_created_by, false)
        returning id into r_result;
    end if;
    return r_result;

END;
$BODY$;

CREATE OR REPLACE FUNCTION rightsflow.update_hierarchy_root_ids()
    RETURNS trigger
    LANGUAGE 'plpgsql'
    COST 100
    VOLATILE NOT LEAKPROOF
AS $BODY$
DECLARE
    v_affected_oip_id INTEGER;
BEGIN
    -- Определяем затронутый узел
    IF TG_OP = 'DELETE' THEN
        v_affected_oip_id := OLD.ID_OIP;
    ELSE
        v_affected_oip_id := NEW.ID_OIP;
    END IF;

    -- Одним запросом обновляем все затронутые узлы
    WITH RECURSIVE affected_nodes AS (
        SELECT v_affected_oip_id as node_id

        UNION ALL

        SELECT h.ID_OIP
        FROM affected_nodes an
                 JOIN KLF_OIP_HIERARCHY h ON h.ID_PARENT = an.node_id
    ),
                   new_root_ids AS (
                       SELECT
                           an.node_id,
                           COALESCE(
                                   (
                                       WITH RECURSIVE parent_chain AS (
                                           SELECT
                                               an.node_id as start_id,
                                               an.node_id as current_id,
                                               0 as lvl

                                           UNION ALL

                                           SELECT
                                               pc.start_id,
                                               h.ID_PARENT,
                                               pc.lvl + 1
                                           FROM parent_chain pc
                                                    JOIN KLF_OIP_HIERARCHY h ON h.ID_OIP = pc.current_id and acl_sync
                                           WHERE pc.lvl < 20
                                       )
                                       SELECT current_id
                                       FROM parent_chain
                                       WHERE start_id = an.node_id
                                       ORDER BY lvl DESC
                                       LIMIT 1
                                   ),
                                   an.node_id
                           ) as new_root_id
                       FROM affected_nodes an
                   )
    UPDATE KLF_OIP o
    SET ROOT_ID = nri.new_root_id
    FROM new_root_ids nri
    WHERE o.ID = nri.node_id
      AND (o.ROOT_ID IS DISTINCT FROM nri.new_root_id);  -- Обновляем только если изменилось

    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    ELSE
        RETURN NEW;
    END IF;
END;
$BODY$;

CREATE OR REPLACE FUNCTION rightsflow.initialize_root_ids(
)
    RETURNS TABLE(updated_count integer, execution_time_ms bigint, processed_levels integer, max_depth integer)
    LANGUAGE 'plpgsql'
    COST 100
    VOLATILE PARALLEL UNSAFE
    ROWS 1000

AS $BODY$

DECLARE
    v_start_time TIMESTAMPTZ;
    v_updated_count INTEGER := 0;
    v_batch_count INTEGER;
    v_current_level INTEGER := 0;
    v_has_more BOOLEAN := TRUE;
BEGIN
    v_start_time := clock_timestamp();

    RAISE NOTICE 'Starting ROOT_ID initialization...';

    -- ШАГ 1: Найти и обновить корневые узлы (которые не имеют родителя)
    UPDATE KLF_OIP o
    SET ROOT_ID = o.ID
    WHERE NOT EXISTS (
        SELECT 1 FROM KLF_OIP_HIERARCHY h WHERE h.ID_OIP = o.ID
    );

    GET DIAGNOSTICS v_batch_count = ROW_COUNT;
    v_updated_count := v_batch_count;

    RAISE NOTICE 'Level 0 (roots): % nodes updated', v_batch_count;

    -- ШАГ 2: Итеративно обрабатываем уровни иерархии сверху вниз
    WHILE v_has_more AND v_current_level < 50 LOOP  -- Защита от бесконечного цикла
    v_current_level := v_current_level + 1;

    -- Обновляем узлы, у которых родитель уже имеет ROOT_ID,
    -- а сам узел еще не обработан
    UPDATE KLF_OIP child
    SET ROOT_ID = parent.ROOT_ID
    FROM KLF_OIP_HIERARCHY h
             JOIN KLF_OIP parent ON parent.ID = h.ID_PARENT and h.acl_sync
    WHERE child.ID = h.ID_OIP
      AND child.ROOT_ID IS NULL
      AND child.acl_sync
      AND parent.ROOT_ID IS NOT NULL;

    GET DIAGNOSTICS v_batch_count = ROW_COUNT;
    v_updated_count := v_updated_count + v_batch_count;

    RAISE NOTICE 'Level %: % nodes updated', v_current_level, v_batch_count;

    -- Если ничего не обновили, значит закончили
    v_has_more := (v_batch_count > 0);
        END LOOP;

    -- ШАГ 3: Проверяем, остались ли необработанные узлы (возможны циклы)
    IF EXISTS (SELECT 1 FROM KLF_OIP WHERE ROOT_ID IS NULL LIMIT 1) THEN
        RAISE WARNING 'Found nodes with NULL ROOT_ID - possible cycles in hierarchy!';

        -- Для оставшихся узлов устанавливаем ROOT_ID = ID (считаем их корнями)
        UPDATE KLF_OIP
        SET ROOT_ID = ID
        WHERE ROOT_ID IS NULL;

        GET DIAGNOSTICS v_batch_count = ROW_COUNT;
        v_updated_count := v_updated_count + v_batch_count;

        RAISE WARNING 'Set ROOT_ID = ID for % orphaned nodes', v_batch_count;
    END IF;

    RETURN QUERY SELECT
                     v_updated_count,
                     EXTRACT(MILLISECONDS FROM (clock_timestamp() - v_start_time))::BIGINT,
                     v_current_level,
                     v_current_level as max_depth;
END;
$BODY$;