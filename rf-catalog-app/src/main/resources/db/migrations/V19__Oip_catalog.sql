-- =====================================================================================
-- V19: Каталоги ОИС
--   * таблицы KLF_OIP_CATALOG / KLF_OIP_CATALOG_CONTENT
--   * функции пакета pkg_oip для работы с каталогами
--
-- Модель состава каталога (KLF_OIP_CATALOG_CONTENT):
--   * корневой ОИС каталога хранится строкой ID_PARENT = ID_OIP;
--   * связь «родитель → потомок» внутри каталога хранится строкой ID_PARENT <> ID_OIP;
--   * ОИС «присутствует» в каталоге, если по нему есть хотя бы одна строка (ID_OIP = ОИС).
--
-- Коды ошибок (RAISE ... USING ERRCODE):
--   P0002 — каталог не найден                     → 404 (транслируется в сервисе)
--   22023 — неверные входные параметры            → 400 (транслируется в сервисе)
--   20161 — удаление непустого каталога           → 409 (GlobalExceptionHandler, диапазон 20100..20200)
-- =====================================================================================

CREATE TABLE IF NOT EXISTS KLF_OIP_CATALOG (
    ID          SERIAL PRIMARY KEY,
    NAME        VARCHAR(255) NOT NULL,
    DESCRIPTION TEXT,
    CREATED_BY  VARCHAR(20)  NOT NULL,
    CREATED_AT  TIMESTAMPTZ  NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UPDATED_BY  VARCHAR(20),
    UPDATED_AT  TIMESTAMPTZ
);
COMMENT ON TABLE KLF_OIP_CATALOG IS 'Каталог ОИС';
CREATE INDEX IF NOT EXISTS idx_klf_oip_cat_trgm ON KLF_OIP_CATALOG USING gin (NAME gin_trgm_ops);

CREATE TABLE IF NOT EXISTS KLF_OIP_CATALOG_CONTENT (
    ID         SERIAL PRIMARY KEY,
    ID_CATALOG INTEGER NOT NULL REFERENCES KLF_OIP_CATALOG(ID),
    ID_PARENT  INTEGER NOT NULL REFERENCES KLF_OIP(ID),
    ID_OIP     INTEGER NOT NULL REFERENCES KLF_OIP(ID),
    CREATED_BY VARCHAR(20)  NOT NULL,
    CREATED_AT TIMESTAMPTZ  NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UPDATED_BY VARCHAR(20),
    UPDATED_AT TIMESTAMPTZ
);
COMMENT ON TABLE KLF_OIP_CATALOG_CONTENT IS 'Состав каталога ОИС';
COMMENT ON COLUMN KLF_OIP_CATALOG_CONTENT.ID_PARENT IS 'Родитель ОИС в каталоге. Для корневых ОИС каталога ID_PARENT = ID_OIP';

CREATE INDEX IF NOT EXISTS idx_klf_oip_cat_cat    ON KLF_OIP_CATALOG_CONTENT(ID_CATALOG);
CREATE INDEX IF NOT EXISTS idx_klf_oip_cat_parent ON KLF_OIP_CATALOG_CONTENT(ID_PARENT);
CREATE INDEX IF NOT EXISTS idx_klf_oip_cat_oip    ON KLF_OIP_CATALOG_CONTENT(ID_OIP);
CREATE UNIQUE INDEX IF NOT EXISTS UNQ_KLF_OIP_CATALOG_CONTENT ON KLF_OIP_CATALOG_CONTENT(ID_CATALOG, ID_PARENT, ID_OIP);
-- Поиск присутствия ОИС в каталоге (id_catalog, id_oip) — используется при выдаче родителей и при удалении
CREATE INDEX IF NOT EXISTS idx_klf_oip_cat_cat_oip ON KLF_OIP_CATALOG_CONTENT(ID_CATALOG, ID_OIP);

CREATE SCHEMA IF NOT EXISTS pkg_oip;
ALTER SCHEMA pkg_oip OWNER TO rightsflow;

-- -------------------------------------------------------------------------------------
-- Создание каталога
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pkg_oip.ins_klf_oip_catalog(
    p_name        character varying,
    p_description text,
    p_username    character varying)
    RETURNS integer
    LANGUAGE plpgsql
    VOLATILE
    SET search_path = rightsflow
AS $BODY$
DECLARE
    v_id integer;
BEGIN
    IF p_name IS NULL OR btrim(p_name) = '' THEN
        RAISE EXCEPTION 'Название каталога ОИС не может быть пустым' USING ERRCODE = '22023';
    END IF;

    INSERT INTO klf_oip_catalog (name, description, created_by)
    VALUES (btrim(p_name), p_description, p_username)
    RETURNING id INTO v_id;

    RETURN v_id;
END;
$BODY$;

-- -------------------------------------------------------------------------------------
-- Изменение каталога (полная замена name/description)
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pkg_oip.upd_klf_oip_catalog(
    p_id          integer,
    p_name        character varying,
    p_description text,
    p_username    character varying)
    RETURNS integer
    LANGUAGE plpgsql
    VOLATILE
    SET search_path = rightsflow
AS $BODY$
BEGIN
    IF p_name IS NULL OR btrim(p_name) = '' THEN
        RAISE EXCEPTION 'Название каталога ОИС не может быть пустым' USING ERRCODE = '22023';
    END IF;

    UPDATE klf_oip_catalog
       SET name        = btrim(p_name),
           description = p_description,
           updated_by  = p_username,
           updated_at  = CURRENT_TIMESTAMP
     WHERE id = p_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Каталог ОИС [id = %] не найден', p_id USING ERRCODE = 'P0002';
    END IF;

    RETURN p_id;
END;
$BODY$;

-- -------------------------------------------------------------------------------------
-- Корневые ОИС каталога (ID_PARENT = ID_OIP) в алфавитном порядке названий.
-- has_parent / has_children / children_count вычисляются в контексте каталога.
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pkg_oip.get_catalog_content(
    p_id_catalog integer)
    RETURNS TABLE (
        id                  integer,
        guid                character varying,
        id_oip_super_type   integer,
        id_oip_type         integer,
        name                character varying,
        part_num            integer,
        part_count          integer,
        duration            text,
        oip_super_type_name character varying,
        oip_type_name       character varying,
        description         text,
        has_parent          boolean,
        has_children        boolean,
        children_count      integer,
        native_name         character varying,
        full_name           character varying,
        release_year        character varying,
        created_by          character varying,
        created_at          timestamptz,
        updated_by          character varying,
        updated_at          timestamptz)
    LANGUAGE plpgsql
    STABLE
    SET search_path = rightsflow
AS $BODY$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM klf_oip_catalog k WHERE k.id = p_id_catalog) THEN
        RAISE EXCEPTION 'Каталог ОИС [id = %] не найден', p_id_catalog USING ERRCODE = 'P0002';
    END IF;

    RETURN QUERY
    SELECT o.id,
           o.guid,
           o.id_oip_super_type,
           o.id_oip_type,
           o.name,
           o.part_num,
           o.part_count,
           o.duration::text,
           st.name,
           t.name,
           o.description,
           EXISTS (SELECT 1
                     FROM klf_oip_catalog_content x
                    WHERE x.id_catalog = c.id_catalog
                      AND x.id_oip = o.id
                      AND x.id_parent <> x.id_oip),
           cc.cnt > 0,
           cc.cnt,
           o.native_name,
           o.full_name,
           o.release_year,
           o.created_by,
           o.created_at,
           o.updated_by,
           o.updated_at
      FROM klf_oip_catalog_content c
      JOIN klf_oip o ON o.id = c.id_oip
      LEFT JOIN lov_oip_super_type st ON st.id = o.id_oip_super_type
      LEFT JOIN lov_oip_type t        ON t.id = o.id_oip_type
      CROSS JOIN LATERAL (
            SELECT count(*)::integer AS cnt
              FROM klf_oip_catalog_content x
             WHERE x.id_catalog = c.id_catalog
               AND x.id_parent = o.id
               AND x.id_oip <> o.id
      ) cc
     WHERE c.id_catalog = p_id_catalog
       AND c.id_parent = c.id_oip
     ORDER BY o.name, o.id;
END;
$BODY$;

-- -------------------------------------------------------------------------------------
-- Прямые потомки (глубина 1) заданного родителя внутри каталога, с пагинацией и сортировкой.
--   p_sort : name | id | partNum | createdAt   (по умолчанию name)
--   parents: JSON-массив [{id, name}] родителей ОИС внутри каталога
--   total_count — общее количество строк без учёта LIMIT/OFFSET
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pkg_oip.get_catalog_children(
    p_id_catalog integer,
    p_id_parent  integer,
    p_sort       text,
    p_desc       boolean,
    p_limit      integer,
    p_offset     bigint)
    RETURNS TABLE (
        id                  integer,
        guid                character varying,
        id_oip_super_type   integer,
        id_oip_type         integer,
        name                character varying,
        part_num            integer,
        part_count          integer,
        duration            text,
        oip_super_type_name character varying,
        oip_type_name       character varying,
        description         text,
        has_parent          boolean,
        has_children        boolean,
        children_count      integer,
        native_name         character varying,
        full_name           character varying,
        release_year        character varying,
        parents             json,
        created_by          character varying,
        created_at          timestamptz,
        updated_by          character varying,
        updated_at          timestamptz,
        total_count         bigint)
    LANGUAGE plpgsql
    STABLE
    SET search_path = rightsflow
AS $BODY$
DECLARE
    v_sort text := coalesce(p_sort, 'name');
    v_desc boolean := coalesce(p_desc, false);
BEGIN
    IF NOT EXISTS (SELECT 1 FROM klf_oip_catalog k WHERE k.id = p_id_catalog) THEN
        RAISE EXCEPTION 'Каталог ОИС [id = %] не найден', p_id_catalog USING ERRCODE = 'P0002';
    END IF;
    IF v_sort NOT IN ('name', 'id', 'partNum', 'createdAt') THEN
        RAISE EXCEPTION 'Недопустимое поле сортировки: %', v_sort USING ERRCODE = '22023';
    END IF;

    RETURN QUERY
    SELECT o.id,
           o.guid,
           o.id_oip_super_type,
           o.id_oip_type,
           o.name,
           o.part_num,
           o.part_count,
           o.duration::text,
           st.name,
           t.name,
           o.description,
           true,                    -- у прямого потомка в каталоге родитель есть всегда
           cc.cnt > 0,
           cc.cnt,
           o.native_name,
           o.full_name,
           o.release_year,
           coalesce((SELECT json_agg(json_build_object('id', p.id, 'name', p.name) ORDER BY p.id)
                       FROM klf_oip_catalog_content x
                       JOIN klf_oip p ON p.id = x.id_parent
                      WHERE x.id_catalog = c.id_catalog
                        AND x.id_oip = o.id
                        AND x.id_parent <> x.id_oip), '[]'::json),
           o.created_by,
           o.created_at,
           o.updated_by,
           o.updated_at,
           count(*) OVER ()
      FROM klf_oip_catalog_content c
      JOIN klf_oip o ON o.id = c.id_oip
      LEFT JOIN lov_oip_super_type st ON st.id = o.id_oip_super_type
      LEFT JOIN lov_oip_type t        ON t.id = o.id_oip_type
      CROSS JOIN LATERAL (
            SELECT count(*)::integer AS cnt
              FROM klf_oip_catalog_content x
             WHERE x.id_catalog = c.id_catalog
               AND x.id_parent = o.id
               AND x.id_oip <> o.id
      ) cc
     WHERE c.id_catalog = p_id_catalog
       AND c.id_parent = p_id_parent
       AND c.id_oip <> c.id_parent
     ORDER BY
           CASE WHEN v_sort = 'name'      AND NOT v_desc THEN o.name END ASC,
           CASE WHEN v_sort = 'name'      AND v_desc     THEN o.name END DESC,
           CASE WHEN v_sort = 'partNum'   AND NOT v_desc THEN o.part_num END ASC,
           CASE WHEN v_sort = 'partNum'   AND v_desc     THEN o.part_num END DESC,
           CASE WHEN v_sort = 'createdAt' AND NOT v_desc THEN o.created_at END ASC,
           CASE WHEN v_sort = 'createdAt' AND v_desc     THEN o.created_at END DESC,
           CASE WHEN v_sort = 'id'        AND v_desc     THEN o.id END DESC,
           o.id ASC
     LIMIT p_limit OFFSET p_offset;
END;
$BODY$;

-- -------------------------------------------------------------------------------------
-- Список каталогов с фильтром по названию входящих в каталог ОИС.
--   p_filter: подстрока без учёта регистра (ILIKE, использует idx_klf_oip_name_trgm);
--             NULL или пустая строка — без фильтра. Символы % _ \ экранируются.
--   p_sort  : name | id | createdAt | updatedAt   (по умолчанию name)
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pkg_oip.find_catalogs(
    p_filter text,
    p_sort   text,
    p_desc   boolean,
    p_limit  integer,
    p_offset bigint)
    RETURNS TABLE (
        id          integer,
        name        character varying,
        description text,
        created_by  character varying,
        created_at  timestamptz,
        updated_by  character varying,
        updated_at  timestamptz,
        total_count bigint)
    LANGUAGE plpgsql
    STABLE
    SET search_path = rightsflow
AS $BODY$
DECLARE
    v_sort    text    := coalesce(p_sort, 'name');
    v_desc    boolean := coalesce(p_desc, false);
    v_pattern text;
BEGIN
    IF v_sort NOT IN ('name', 'id', 'createdAt', 'updatedAt') THEN
        RAISE EXCEPTION 'Недопустимое поле сортировки: %', v_sort USING ERRCODE = '22023';
    END IF;

    IF p_filter IS NOT NULL AND btrim(p_filter) <> '' THEN
        v_pattern := '%' || replace(replace(replace(btrim(p_filter), '\', '\\'), '%', '\%'), '_', '\_') || '%';
    END IF;

    RETURN QUERY
    SELECT k.id,
           k.name,
           k.description,
           k.created_by,
           k.created_at,
           k.updated_by,
           k.updated_at,
           count(*) OVER ()
      FROM klf_oip_catalog k
     WHERE v_pattern IS NULL
        OR EXISTS (SELECT 1
                     FROM klf_oip_catalog_content c
                     JOIN klf_oip o ON o.id = c.id_oip
                    WHERE c.id_catalog = k.id
                      AND o.name ILIKE v_pattern)
     ORDER BY
           CASE WHEN v_sort = 'name'      AND NOT v_desc THEN k.name END ASC,
           CASE WHEN v_sort = 'name'      AND v_desc     THEN k.name END DESC,
           CASE WHEN v_sort = 'createdAt' AND NOT v_desc THEN k.created_at END ASC,
           CASE WHEN v_sort = 'createdAt' AND v_desc     THEN k.created_at END DESC,
           CASE WHEN v_sort = 'updatedAt' AND NOT v_desc THEN k.updated_at END ASC NULLS FIRST,
           CASE WHEN v_sort = 'updatedAt' AND v_desc     THEN k.updated_at END DESC NULLS LAST,
           CASE WHEN v_sort = 'id'        AND v_desc     THEN k.id END DESC,
           k.id ASC
     LIMIT p_limit OFFSET p_offset;
END;
$BODY$;

-- -------------------------------------------------------------------------------------
-- Проверка списка ID ОИС: не пустой, все ОИС существуют. Возвращает массив без дублей и NULL.
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pkg_oip.check_oip_ids(p_ids integer[])
    RETURNS integer[]
    LANGUAGE plpgsql
    STABLE
    SET search_path = rightsflow
AS $BODY$
DECLARE
    v_ids     integer[];
    v_unknown text;
BEGIN
    SELECT array_agg(DISTINCT u) INTO v_ids
      FROM unnest(p_ids) AS u
     WHERE u IS NOT NULL;

    IF v_ids IS NULL THEN
        RAISE EXCEPTION 'Список ID ОИС не может быть пустым' USING ERRCODE = '22023';
    END IF;

    SELECT string_agg(u::text, ', ' ORDER BY u) INTO v_unknown
      FROM unnest(v_ids) AS u
     WHERE NOT EXISTS (SELECT 1 FROM klf_oip o WHERE o.id = u);

    IF v_unknown IS NOT NULL THEN
        RAISE EXCEPTION 'ОИС не найдены: [%]', v_unknown USING ERRCODE = '22023';
    END IF;

    RETURN v_ids;
END;
$BODY$;

-- -------------------------------------------------------------------------------------
-- Блокировка каталога на время изменения состава (сериализует параллельные add/remove).
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pkg_oip.lock_catalog(p_id_catalog integer)
    RETURNS void
    LANGUAGE plpgsql
    VOLATILE
    SET search_path = rightsflow
AS $BODY$
BEGIN
    PERFORM 1 FROM klf_oip_catalog k WHERE k.id = p_id_catalog FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Каталог ОИС [id = %] не найден', p_id_catalog USING ERRCODE = 'P0002';
    END IF;
END;
$BODY$;

-- -------------------------------------------------------------------------------------
-- Добавление ОИС в каталог вместе со всеми потомками (все уровни, по KLF_OIP_HIERARCHY).
--   * переданные ОИС становятся корнями каталога (ID_PARENT = ID_OIP);
--   * связи потомков копируются как есть, но только внутри поддеревьев переданных ОИС;
--   * уже существующие строки пропускаются.
-- Возвращает количество добавленных строк.
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pkg_oip.add_to_catalog(
    p_id_catalog integer,
    p_ids        integer[],
    p_username   character varying)
    RETURNS integer
    LANGUAGE plpgsql
    VOLATILE
    SET search_path = rightsflow
AS $BODY$
DECLARE
    v_ids   integer[];
    v_count integer;
BEGIN
    PERFORM pkg_oip.lock_catalog(p_id_catalog);
    v_ids := pkg_oip.check_oip_ids(p_ids);

    WITH RECURSIVE sub(id_parent, id_oip) AS (
        SELECT h.id_parent, h.id_oip
          FROM klf_oip_hierarchy h
         WHERE h.id_parent = ANY (v_ids)
        UNION
        SELECT h.id_parent, h.id_oip
          FROM klf_oip_hierarchy h
          JOIN sub s ON h.id_parent = s.id_oip
    ),
    rows_to_add AS (
        SELECT u AS id_parent, u AS id_oip FROM unnest(v_ids) AS u
        UNION
        SELECT s.id_parent, s.id_oip FROM sub s
    )
    INSERT INTO klf_oip_catalog_content (id_catalog, id_parent, id_oip, created_by)
    SELECT p_id_catalog, r.id_parent, r.id_oip, p_username
      FROM rows_to_add r
    ON CONFLICT (id_catalog, id_parent, id_oip) DO NOTHING;

    GET DIAGNOSTICS v_count = ROW_COUNT;

    IF v_count > 0 THEN
        UPDATE klf_oip_catalog
           SET updated_by = p_username,
               updated_at = CURRENT_TIMESTAMP
         WHERE id = p_id_catalog;
    END IF;

    RETURN v_count;
END;
$BODY$;

-- -------------------------------------------------------------------------------------
-- Удаление ОИС из каталога вместе с потомками.
--   1) удаляются все строки переданных ОИС (и как корней, и как потомков);
--   2) каскадно удаляются связи, чей родитель больше не присутствует в каталоге.
--      Потомок, у которого в каталоге остался другой родитель (или он сам является корнем
--      каталога), сохраняется вместе с этой связью.
-- Возвращает количество удалённых строк. ОИС, отсутствующие в каталоге, игнорируются.
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pkg_oip.remove_from_catalog(
    p_id_catalog integer,
    p_ids        integer[],
    p_username   character varying)
    RETURNS integer
    LANGUAGE plpgsql
    VOLATILE
    SET search_path = rightsflow
AS $BODY$
DECLARE
    v_ids   integer[];
    v_count integer;
    v_step  integer;
BEGIN
    PERFORM pkg_oip.lock_catalog(p_id_catalog);
    v_ids := pkg_oip.check_oip_ids(p_ids);

    DELETE FROM klf_oip_catalog_content c
     WHERE c.id_catalog = p_id_catalog
       AND c.id_oip = ANY (v_ids);
    GET DIAGNOSTICS v_count = ROW_COUNT;

    -- Каскад по уровням: удаляем «осиротевшие» связи, пока они есть.
    -- Глубина иерархии ограничена, цикл завершается не позже чем через depth итераций.
    IF v_count > 0 THEN
        LOOP
            DELETE FROM klf_oip_catalog_content c
             WHERE c.id_catalog = p_id_catalog
               AND c.id_parent <> c.id_oip
               AND NOT EXISTS (SELECT 1
                                 FROM klf_oip_catalog_content x
                                WHERE x.id_catalog = p_id_catalog
                                  AND x.id_oip = c.id_parent);
            GET DIAGNOSTICS v_step = ROW_COUNT;
            EXIT WHEN v_step = 0;
            v_count := v_count + v_step;
        END LOOP;

        UPDATE klf_oip_catalog
           SET updated_by = p_username,
               updated_at = CURRENT_TIMESTAMP
         WHERE id = p_id_catalog;
    END IF;

    RETURN v_count;
END;
$BODY$;

-- -------------------------------------------------------------------------------------
-- Удаление каталога.
--   p_delete_content = true  — предварительно удаляется состав каталога;
--   p_delete_content = false — если состав не пуст, ошибка 20161 (409).
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pkg_oip.delete_catalog(
    p_id_catalog     integer,
    p_delete_content boolean)
    RETURNS void
    LANGUAGE plpgsql
    VOLATILE
    SET search_path = rightsflow
AS $BODY$
BEGIN
    PERFORM pkg_oip.lock_catalog(p_id_catalog);

    IF coalesce(p_delete_content, false) THEN
        DELETE FROM klf_oip_catalog_content c WHERE c.id_catalog = p_id_catalog;
    ELSIF EXISTS (SELECT 1 FROM klf_oip_catalog_content c WHERE c.id_catalog = p_id_catalog) THEN
        RAISE EXCEPTION 'Каталог ОИС [id = %] не пуст. Удалите состав каталога или укажите deleteContent = true', p_id_catalog
            USING ERRCODE = '20161';
    END IF;

    DELETE FROM klf_oip_catalog k WHERE k.id = p_id_catalog;
END;
$BODY$;
