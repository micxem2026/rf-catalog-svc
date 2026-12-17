package me.rightsflow.oips.service

import me.rightsflow.common.config.SecuritySubjectProvider
import me.rightsflow.common.exception.EntityNotFoundWithClsException
import me.rightsflow.oips.dto.request.OipCatalogContentRequest
import me.rightsflow.oips.dto.request.OipCatalogRequest
import me.rightsflow.oips.dto.response.OipCatalogChangeResultDto
import me.rightsflow.oips.dto.response.OipCatalogContentDto
import me.rightsflow.oips.dto.response.OipCatalogDto
import me.rightsflow.oips.dto.response.OipCatalogItemDto
import me.rightsflow.oips.repository.OipCatalogRepository
import org.postgresql.util.PSQLException
import org.springframework.dao.DataAccessException
import org.springframework.data.domain.Page
import org.springframework.data.domain.PageImpl
import org.springframework.data.domain.Pageable
import org.springframework.stereotype.Service
import org.springframework.transaction.annotation.Transactional

@Service
class OipCatalogService(
    private val repo: OipCatalogRepository,
    private val subProvider: SecuritySubjectProvider
) {

    companion object {
        private const val NAME_MAX_LENGTH = 255

        val CHILDREN_SORT_FIELDS = setOf("name", "id", "partNum", "createdAt")
        val CATALOG_SORT_FIELDS = setOf("name", "id", "createdAt", "updatedAt")
        private const val DEFAULT_SORT = "name"
    }

    // --------------------------------------------------------------------------- чтение

    @Transactional(readOnly = true)
    fun getById(id: Int, showContent: Boolean): OipCatalogContentDto {
        val catalog = repo.findById(id) ?: throw notFound(id)
        val content = if (showContent) translate(id) { repo.getContent(id) } else emptyList()
        return OipCatalogContentDto(
            id = catalog.id,
            name = catalog.name,
            description = catalog.description,
            createdBy = catalog.createdBy,
            createdAt = catalog.createdAt,
            updatedBy = catalog.updatedBy,
            updatedAt = catalog.updatedAt,
            content = content
        )
    }

    @Transactional(readOnly = true)
    fun findChildren(idCatalog: Int, idParent: Int, pageable: Pageable): Page<OipCatalogItemDto> {
        val (sort, desc) = pageable.singleSort(CHILDREN_SORT_FIELDS)
        return translate(idCatalog) {
            var chunk = repo.findChildren(idCatalog, idParent, sort, desc, pageable.pageSize, pageable.offset)
            // Страница за пределами выборки: total_count берём отдельным лёгким запросом
            if (chunk.rows.isEmpty() && pageable.offset > 0) {
                chunk = chunk.copy(total = repo.findChildren(idCatalog, idParent, sort, desc, 1, 0).total)
            }
            PageImpl(chunk.rows, pageable, chunk.total)
        }
    }

    @Transactional(readOnly = true)
    fun findCatalogs(filter: String?, pageable: Pageable): Page<OipCatalogDto> {
        val (sort, desc) = pageable.singleSort(CATALOG_SORT_FIELDS)
        val f = filter?.trim()?.takeIf { it.isNotEmpty() }
        return translate(null) {
            var chunk = repo.findCatalogs(f, sort, desc, pageable.pageSize, pageable.offset)
            if (chunk.rows.isEmpty() && pageable.offset > 0) {
                chunk = chunk.copy(total = repo.findCatalogs(f, sort, desc, 1, 0).total)
            }
            PageImpl(chunk.rows, pageable, chunk.total)
        }
    }

    // ---------------------------------------------------------------- каталог: CUD

    @Transactional
    fun create(req: OipCatalogRequest): OipCatalogDto {
        val name = validName(req.name)
        val id = translate(null) { repo.insert(name, req.description, subProvider.currentSub()) }
        return repo.findById(id) ?: throw notFound(id)
    }

    @Transactional
    fun update(id: Int, req: OipCatalogRequest): OipCatalogDto {
        val name = validName(req.name)
        translate(id) { repo.update(id, name, req.description, subProvider.currentSub()) }
        return repo.findById(id) ?: throw notFound(id)
    }

    @Transactional
    fun delete(id: Int, deleteContent: Boolean) {
        translate(id) { repo.delete(id, deleteContent) }
    }

    // ------------------------------------------------------------- состав каталога

    @Transactional
    fun addOips(idCatalog: Int, req: OipCatalogContentRequest): OipCatalogChangeResultDto {
        val ids = validIds(req)
        val affected = translate(idCatalog) { repo.addOips(idCatalog, ids, subProvider.currentSub()) }
        return OipCatalogChangeResultDto(affected)
    }

    @Transactional
    fun removeOips(idCatalog: Int, req: OipCatalogContentRequest): OipCatalogChangeResultDto {
        val ids = validIds(req)
        val affected = translate(idCatalog) { repo.removeOips(idCatalog, ids, subProvider.currentSub()) }
        return OipCatalogChangeResultDto(affected)
    }

    // ---------------------------------------------------------------------- helpers

    private fun validName(name: String?): String {
        val n = name?.trim().orEmpty()
        require(n.isNotEmpty()) { "Название каталога ОИС не может быть пустым" }
        require(n.length <= NAME_MAX_LENGTH) { "Название каталога ОИС не может быть длиннее $NAME_MAX_LENGTH символов" }
        return n
    }

    private fun validIds(req: OipCatalogContentRequest): List<Int> {
        val ids = req.idOip.orEmpty().filterNotNull().distinct()
        require(ids.isNotEmpty()) { "Список ID ОИС (idOip) не может быть пустым" }
        return ids
    }

    /**
     * Сортировка передаётся в PL/pgSQL-функцию как (поле, направление).
     * Поддерживается одно поле из белого списка; без сортировки — по названию.
     */
    private fun Pageable.singleSort(allowed: Set<String>): Pair<String, Boolean> {
        val orders = sort.toList()
        require(orders.size <= 1) { "Поддерживается сортировка только по одному полю" }
        val order = orders.firstOrNull() ?: return DEFAULT_SORT to false
        require(order.property in allowed) {
            "Недопустимое поле сортировки: ${order.property}. Допустимые значения: ${allowed.joinToString()}"
        }
        return order.property to order.isDescending
    }

    private fun notFound(id: Any) = EntityNotFoundWithClsException(id, OipCatalogDto::class.java)

    /**
     * Трансляция ошибок PL/pgSQL-функций pkg_oip:
     *   P0002 → 404, 22023 → 400. Остальные (в т.ч. 20161 → 409) обрабатывает GlobalExceptionHandler.
     */
    private inline fun <T> translate(idCatalog: Int?, block: () -> T): T =
        try {
            block()
        } catch (ex: DataAccessException) {
            val psql = ex.findPsqlException() ?: throw ex
            when (psql.sqlState) {
                "P0002" -> throw notFound(idCatalog ?: "?")
                "22023" -> throw IllegalArgumentException(psql.serverErrorMessage?.message ?: psql.message, ex)
                else -> throw ex
            }
        }

    private fun Throwable.findPsqlException(): PSQLException? {
        var cur: Throwable? = this
        while (cur != null) {
            if (cur is PSQLException) return cur
            cur = cur.cause
        }
        return null
    }
}
