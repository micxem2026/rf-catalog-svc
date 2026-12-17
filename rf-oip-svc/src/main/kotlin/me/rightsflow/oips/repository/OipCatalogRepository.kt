package me.rightsflow.oips.repository

import com.fasterxml.jackson.databind.ObjectMapper
import me.rightsflow.oips.dto.response.OipCatalogDto
import me.rightsflow.oips.dto.response.OipCatalogItemDto
import me.rightsflow.oips.dto.response.ParentInfo
import org.springframework.jdbc.core.RowMapper
import org.springframework.jdbc.core.simple.JdbcClient
import org.springframework.stereotype.Repository
import java.sql.ResultSet
import java.time.OffsetDateTime

/**
 * Доступ к каталогам ОИС.
 *
 * Вся логика работы с составом каталога реализована в PL/pgSQL-функциях пакета pkg_oip
 * (миграция V19__Oip_catalog.sql); репозиторий только вызывает их и маппит результат.
 * Используется JdbcClient: он работает в той же транзакции, что и JPA (JpaTransactionManager),
 * и не конфликтует с приведениями типов `::` в нативном SQL.
 */
@Repository
class OipCatalogRepository(
    private val jdbc: JdbcClient,
    private val objectMapper: ObjectMapper
) {

    /** Порция строк страницы и общее количество строк (total_count из функции). */
    data class PageChunk<T>(val rows: List<T>, val total: Long)

    fun findById(id: Int): OipCatalogDto? =
        jdbc.sql(
            """
            select id, name, description, created_by, created_at, updated_by, updated_at
              from klf_oip_catalog
             where id = ?
            """
        )
            .param(id)
            .query(RowMapper { rs, _ -> rs.toCatalog() })
            .optional()
            .orElse(null)

    fun getContent(idCatalog: Int): List<OipCatalogItemDto> =
        jdbc.sql("select * from pkg_oip.get_catalog_content(?)")
            .param(idCatalog)
            .query(RowMapper { rs, _ -> rs.toItem(emptyList()) })
            .list()

    fun findChildren(
        idCatalog: Int,
        idParent: Int,
        sort: String,
        desc: Boolean,
        limit: Int,
        offset: Long
    ): PageChunk<OipCatalogItemDto> {
        var total = 0L
        val rows = jdbc.sql("select * from pkg_oip.get_catalog_children(?, ?, ?, ?, ?, ?)")
            .params(idCatalog, idParent, sort, desc, limit, offset)
            .query(RowMapper { rs, _ ->
                total = rs.getLong("total_count")
                rs.toItem(parseParents(rs.getString("parents")))
            })
            .list()
        return PageChunk(rows, total)
    }

    fun findCatalogs(
        filter: String?,
        sort: String,
        desc: Boolean,
        limit: Int,
        offset: Long
    ): PageChunk<OipCatalogDto> {
        var total = 0L
        val rows = jdbc.sql("select * from pkg_oip.find_catalogs(?, ?, ?, ?, ?)")
            .params(filter, sort, desc, limit, offset)
            .query(RowMapper { rs, _ ->
                total = rs.getLong("total_count")
                rs.toCatalog()
            })
            .list()
        return PageChunk(rows, total)
    }

    fun insert(name: String, description: String?, createdBy: String): Int =
        jdbc.sql("select pkg_oip.ins_klf_oip_catalog(?, ?, ?)")
            .params(name, description, createdBy)
            .query(Int::class.javaObjectType)
            .single()

    fun update(id: Int, name: String, description: String?, updatedBy: String): Int =
        jdbc.sql("select pkg_oip.upd_klf_oip_catalog(?, ?, ?, ?)")
            .params(id, name, description, updatedBy)
            .query(Int::class.javaObjectType)
            .single()

    fun addOips(idCatalog: Int, ids: List<Int>, createdBy: String): Int =
        jdbc.sql("select pkg_oip.add_to_catalog(?, ?::int[], ?)")
            .params(idCatalog, ids.toTypedArray(), createdBy)
            .query(Int::class.javaObjectType)
            .single()

    fun removeOips(idCatalog: Int, ids: List<Int>, updatedBy: String): Int =
        jdbc.sql("select pkg_oip.remove_from_catalog(?, ?::int[], ?)")
            .params(idCatalog, ids.toTypedArray(), updatedBy)
            .query(Int::class.javaObjectType)
            .single()

    fun delete(idCatalog: Int, deleteContent: Boolean) {
        // функция возвращает void — результат не нужен, но выполнять её нужно через SELECT
        jdbc.sql("select pkg_oip.delete_catalog(?, ?)")
            .params(idCatalog, deleteContent)
            .query()
            .listOfRows()
    }

    // ---------------------------------------------------------------------------------

    private fun parseParents(json: String?): List<ParentInfo> =
        if (json.isNullOrBlank()) emptyList()
        else objectMapper.readValue(json, Array<ParentInfo>::class.java).toList()

    private fun ResultSet.toCatalog() = OipCatalogDto(
        id = getInt("id"),
        name = getString("name"),
        description = getString("description"),
        createdBy = getString("created_by"),
        createdAt = getObject("created_at", OffsetDateTime::class.java),
        updatedBy = getString("updated_by"),
        updatedAt = getObject("updated_at", OffsetDateTime::class.java)
    )

    private fun ResultSet.toItem(parents: List<ParentInfo>) = OipCatalogItemDto(
        id = getInt("id"),
        guid = getString("guid"),
        idOipSuperType = getInt("id_oip_super_type"),
        idOipType = getInt("id_oip_type"),
        name = getString("name"),
        partNum = getInt("part_num"),
        partCount = getInt("part_count"),
        duration = getString("duration"),
        oipSuperTypeName = getString("oip_super_type_name"),
        oipTypeName = getString("oip_type_name"),
        description = getString("description"),
        hasParent = getBoolean("has_parent"),
        hasChildren = getBoolean("has_children"),
        childrenCount = getInt("children_count"),
        nativeName = getString("native_name"),
        fullName = getString("full_name"),
        releaseYear = getString("release_year"),
        parents = parents,
        createdBy = getString("created_by"),
        createdAt = getObject("created_at", OffsetDateTime::class.java),
        updatedBy = getString("updated_by"),
        updatedAt = getObject("updated_at", OffsetDateTime::class.java)
    )
}
