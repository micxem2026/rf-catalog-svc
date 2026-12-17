package me.rightsflow.oips.controller

import io.swagger.v3.oas.annotations.Operation
import io.swagger.v3.oas.annotations.Parameter
import io.swagger.v3.oas.annotations.responses.ApiResponse
import io.swagger.v3.oas.annotations.tags.Tag
import jakarta.validation.Valid
import me.rightsflow.common.config.*
import me.rightsflow.common.entity.CustomPageResponse
import me.rightsflow.common.entity.toCustomResponse
import me.rightsflow.common.permission.annotation.RequiresPermission
import me.rightsflow.oips.dto.request.OipCatalogContentRequest
import me.rightsflow.oips.dto.request.OipCatalogRequest
import me.rightsflow.oips.dto.response.OipCatalogChangeResultDto
import me.rightsflow.oips.dto.response.OipCatalogContentDto
import me.rightsflow.oips.dto.response.OipCatalogDto
import me.rightsflow.oips.dto.response.OipCatalogItemDto
import me.rightsflow.oips.service.OipCatalogService
import org.springdoc.core.annotations.ParameterObject
import org.springframework.data.domain.Pageable
import org.springframework.data.domain.Sort
import org.springframework.data.web.PageableDefault
import org.springframework.http.HttpStatus
import org.springframework.web.bind.annotation.*

@RestController
@RequestMapping("/oips/catalog")
@Tag(name = "Каталоги ОИС", description = "Каталоги ОИС и их состав")
class OipCatalogController(
    private val service: OipCatalogService
) {

    @GetMapping("/{id}")
    @Operation(
        summary = "Получить каталог ОИС по ID",
        description = "Возвращает описание каталога и, при showContent = true, корневые ОИС каталога в алфавитном порядке названий."
    )
    @RequiresPermission("OipCatalogController:GetOipCatalogById", description = "Получение каталога ОИС по ID")
    @ApiResponse(responseCode = "200", description = "Каталог найден")
    @CommonSecurityResponses
    @NotFoundResponse
    @InternalServerErrorResponse
    fun getById(
        @Parameter(description = "ID каталога ОИС", required = true)
        @PathVariable id: Int,
        @Parameter(description = "Выдавать состав каталога (корневые ОИС)", example = "true")
        @RequestParam(required = false, defaultValue = "true") showContent: Boolean
    ): OipCatalogContentDto = service.getById(id, showContent)

    @GetMapping("/{id}/children")
    @Operation(
        summary = "Получить прямых потомков ОИС в каталоге",
        description = "Возвращает ОИС каталога, непосредственно подчинённые idParent (глубина 1). " +
                "Сортировка по одному полю: name (по умолчанию), id, partNum, createdAt."
    )
    @RequiresPermission("OipCatalogController:GetOipCatalogChildren", description = "Получение потомков ОИС в каталоге")
    @ApiResponse(responseCode = "200", description = "Список ОИС получен")
    @ValidationErrorResponse
    @CommonSecurityResponses
    @NotFoundResponse
    @InternalServerErrorResponse
    fun getChildren(
        @Parameter(description = "ID каталога ОИС", required = true)
        @PathVariable id: Int,
        @Parameter(description = "ID ОИС родителя", required = true)
        @RequestParam idParent: Int,
        @PageableDefault(size = 20, sort = ["partNum"], direction = Sort.Direction.ASC) @ParameterObject pageable: Pageable
    ): CustomPageResponse<OipCatalogItemDto> =
        service.findChildren(id, idParent, pageable).toCustomResponse()

    @GetMapping
    @Operation(
        summary = "Поиск каталогов ОИС (с пагинацией)",
        description = "filter — подстрока названия ОИС (без учёта регистра): возвращаются каталоги, " +
                "в составе которых есть такой ОИС. Без фильтра — все каталоги. " +
                "Сортировка по одному полю: name (по умолчанию), id, createdAt, updatedAt."
    )
    @RequiresPermission("OipCatalogController:FindOipCatalogs", description = "Поиск каталогов ОИС")
    @ApiResponse(responseCode = "200", description = "Список каталогов получен")
    @ValidationErrorResponse
    @CommonSecurityResponses
    @InternalServerErrorResponse
    fun findAll(
        @Parameter(description = "Фраза для поиска по названиям ОИС в составе каталога")
        @RequestParam(required = false) filter: String?,
        @PageableDefault(size = 20, sort = ["name"], direction = Sort.Direction.ASC) @ParameterObject pageable: Pageable
    ): CustomPageResponse<OipCatalogDto> =
        service.findCatalogs(filter, pageable).toCustomResponse()

    @PostMapping
    @Operation(summary = "Создать каталог ОИС")
    @RequiresPermission("OipCatalogController:CreateOipCatalog", description = "Создание каталога ОИС")
    @ResponseStatus(HttpStatus.CREATED)
    @ApiResponse(responseCode = "201", description = "Каталог ОИС создан")
    @ValidationErrorResponse
    @CommonSecurityResponses
    @InternalServerErrorResponse
    fun create(@Valid @RequestBody req: OipCatalogRequest): OipCatalogDto = service.create(req)

    @PutMapping("/{id}")
    @Operation(summary = "Изменить каталог ОИС по ID")
    @RequiresPermission("OipCatalogController:UpdateOipCatalog", description = "Изменение каталога ОИС")
    @ApiResponse(responseCode = "200", description = "Каталог ОИС обновлён")
    @ValidationErrorResponse
    @NotFoundResponse
    @CommonSecurityResponses
    @InternalServerErrorResponse
    fun update(
        @Parameter(description = "ID каталога ОИС", required = true)
        @PathVariable id: Int,
        @Valid @RequestBody req: OipCatalogRequest
    ): OipCatalogDto = service.update(id, req)

    @PostMapping("/{id}")
    @Operation(
        summary = "Добавить ОИС в каталог",
        description = "Переданные ОИС становятся корнями каталога; вместе с ними добавляются все их потомки " +
                "(по иерархии ОИС, на всю глубину). Уже присутствующие в каталоге связи пропускаются."
    )
    @RequiresPermission("OipCatalogController:AddOipsToCatalog", description = "Добавление ОИС в каталог")
    @ApiResponse(responseCode = "200", description = "ОИС добавлены")
    @ValidationErrorResponse
    @NotFoundResponse
    @CommonSecurityResponses
    @InternalServerErrorResponse
    fun addOips(
        @Parameter(description = "ID каталога ОИС", required = true)
        @PathVariable id: Int,
        @Valid @RequestBody req: OipCatalogContentRequest
    ): OipCatalogChangeResultDto = service.addOips(id, req)

    @PostMapping("/{id}/remove")
    @Operation(
        summary = "Удалить ОИС из каталога",
        description = "Удаляет переданные ОИС и их потомков. Потомок, у которого в каталоге остался другой родитель " +
                "(или который сам является корнем каталога), сохраняется."
    )
    @RequiresPermission("OipCatalogController:RemoveOipsFromCatalog", description = "Удаление ОИС из каталога")
    @ApiResponse(responseCode = "200", description = "ОИС удалены")
    @ValidationErrorResponse
    @NotFoundResponse
    @CommonSecurityResponses
    @InternalServerErrorResponse
    fun removeOips(
        @Parameter(description = "ID каталога ОИС", required = true)
        @PathVariable id: Int,
        @Valid @RequestBody req: OipCatalogContentRequest
    ): OipCatalogChangeResultDto = service.removeOips(id, req)

    @DeleteMapping("/{id}")
    @Operation(
        summary = "Удалить каталог ОИС",
        description = "deleteContent = true — предварительно удаляется состав каталога. " +
                "deleteContent = false и каталог не пуст — 409."
    )
    @RequiresPermission("OipCatalogController:DeleteOipCatalog", description = "Удаление каталога ОИС")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    @ApiResponse(responseCode = "204", description = "Каталог ОИС удалён")
    @NotFoundResponse
    @ConflictResponse
    @CommonSecurityResponses
    @InternalServerErrorResponse
    fun delete(
        @Parameter(description = "ID каталога ОИС", required = true)
        @PathVariable id: Int,
        @Parameter(description = "Предварительно удалить состав каталога", example = "false")
        @RequestParam(required = false, defaultValue = "false") deleteContent: Boolean
    ) {
        service.delete(id, deleteContent)
    }
}
