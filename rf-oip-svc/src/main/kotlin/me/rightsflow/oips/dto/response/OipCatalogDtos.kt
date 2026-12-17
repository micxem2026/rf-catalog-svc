package me.rightsflow.oips.dto.response

import io.swagger.v3.oas.annotations.media.Schema
import java.time.OffsetDateTime

@Schema(description = "Каталог ОИС")
data class OipCatalogDto(
    @field:Schema(description = "ID каталога", example = "1")
    val id: Int,
    @field:Schema(description = "Название каталога", example = "Новогодняя подборка")
    val name: String,
    @field:Schema(description = "Описание каталога")
    val description: String?,
    @field:Schema(description = "Пользователь, создавший запись", example = "admin")
    val createdBy: String,
    @field:Schema(description = "Дата и время создания записи", example = "2026-01-01T00:00:00Z")
    val createdAt: OffsetDateTime,
    @field:Schema(description = "Пользователь, обновивший запись", example = "admin")
    val updatedBy: String?,
    @field:Schema(description = "Дата и время обновления записи", example = "2026-01-01T00:00:00Z")
    val updatedAt: OffsetDateTime?
)

@Schema(description = "Каталог ОИС с составом (корневые ОИС каталога)")
data class OipCatalogContentDto(
    @field:Schema(description = "ID каталога", example = "1")
    val id: Int,
    @field:Schema(description = "Название каталога", example = "Новогодняя подборка")
    val name: String,
    @field:Schema(description = "Описание каталога")
    val description: String?,
    @field:Schema(description = "Пользователь, создавший запись", example = "admin")
    val createdBy: String,
    @field:Schema(description = "Дата и время создания записи", example = "2026-01-01T00:00:00Z")
    val createdAt: OffsetDateTime,
    @field:Schema(description = "Пользователь, обновивший запись", example = "admin")
    val updatedBy: String?,
    @field:Schema(description = "Дата и время обновления записи", example = "2026-01-01T00:00:00Z")
    val updatedAt: OffsetDateTime?,
    @field:Schema(description = "Корневые ОИС каталога в алфавитном порядке названий (пусто при showContent = false)")
    val content: List<OipCatalogItemDto> = emptyList()
)

@Schema(description = "ОИС в составе каталога")
data class OipCatalogItemDto(
    @field:Schema(description = "ID", example = "1")
    val id: Int,
    @field:Schema(description = "GUID", example = "013-123456789")
    val guid: String?,
    @field:Schema(description = "ID вида ОИС", example = "1")
    val idOipSuperType: Int,
    @field:Schema(description = "ID типа ОИС", example = "1")
    val idOipType: Int,
    @field:Schema(description = "Название ОИС", example = "Москва слезам не верит")
    val name: String,
    @field:Schema(description = "Номер ОИС в пределах типа", example = "0")
    val partNum: Int,
    @field:Schema(description = "Количество дочерних ОИС", example = "0")
    val partCount: Int,
    @field:Schema(description = "Длительность в текстовом формате", example = "01:56:12")
    val duration: String?,
    @field:Schema(description = "Наименование вида ОИС", example = "Видео")
    val oipSuperTypeName: String?,
    @field:Schema(description = "Наименование типа ОИС", example = "Фильм")
    val oipTypeName: String?,
    @field:Schema(description = "Описание", example = "Описание ОИС")
    val description: String?,
    @field:Schema(description = "Наличие родителя у ОИС в каталоге", example = "false")
    val hasParent: Boolean,
    @field:Schema(description = "Наличие потомков у ОИС в каталоге", example = "false")
    val hasChildren: Boolean,
    @field:Schema(description = "Количество прямых потомков у ОИС в каталоге", example = "0")
    val childrenCount: Int,
    @field:Schema(description = "Оригинальное название ОИС")
    val nativeName: String?,
    @field:Schema(description = "Полное название ОИС")
    val fullName: String?,
    @field:Schema(description = "Год производства")
    val releaseYear: String?,
    @field:Schema(description = "Родители ОИС в каталоге")
    val parents: List<ParentInfo> = emptyList(),
    @field:Schema(description = "Пользователь, создавший запись", example = "admin")
    val createdBy: String,
    @field:Schema(description = "Дата и время создания записи", example = "2026-01-01T00:00:00Z")
    val createdAt: OffsetDateTime,
    @field:Schema(description = "Пользователь, обновивший запись", example = "admin")
    val updatedBy: String?,
    @field:Schema(description = "Дата и время обновления записи", example = "2026-01-01T00:00:00Z")
    val updatedAt: OffsetDateTime?
)

@Schema(description = "Результат изменения состава каталога ОИС")
data class OipCatalogChangeResultDto(
    @field:Schema(description = "Количество добавленных / удалённых строк состава каталога (с учётом потомков)", example = "12")
    val affected: Int
)
