package me.rightsflow.oips.dto.request

import io.swagger.v3.oas.annotations.media.Schema
import jakarta.validation.constraints.NotBlank
import jakarta.validation.constraints.NotEmpty
import jakarta.validation.constraints.Size

@Schema(description = "Создание / изменение каталога ОИС")
data class OipCatalogRequest(

    @field:Schema(description = "Название каталога ОИС", example = "Новогодняя подборка", requiredMode = Schema.RequiredMode.REQUIRED)
    @field:NotBlank
    @field:Size(max = 255)
    val name: String? = null,

    @field:Schema(description = "Описание каталога ОИС", example = "Фильмы для показа в праздничные дни")
    val description: String? = null
)

@Schema(description = "Список ID ОИС для добавления в каталог / удаления из каталога")
data class OipCatalogContentRequest(

    @field:Schema(description = "Список ID ОИС", example = "[1, 2, 3]", requiredMode = Schema.RequiredMode.REQUIRED)
    @field:NotEmpty
    val idOip: List<Int?>? = null
)
