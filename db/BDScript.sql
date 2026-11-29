/* =====================================================================
   ИС «Нормы-М» — полный скрипт развертывания (PostgreSQL)
   Разделы:
     1) очистка старых объектов
     2) таблицы
     3) индексы и первичные ключи
     4) внешние ключи
     5) данные (справочники → сущности → нормы)
     6) синхронизация sequence
     7) серверная часть (views, functions, procedures)
     7а) расчётные функции для приложения (запросы ТЗ 1, 2, 3, 6)
     8) демо-прогон
     9) автотесты триггеров, процедур и расчётных функций (данные не меняют)
   Запуск: psql -d normy_m -U mkiselyov -f normy_m_full.sql -v ON_ERROR_STOP=1

   Принятые соглашения по нормам:
     * Significance_of_the_norm — итоговое значение нормы, потери в него
       уже включены; Loss_coefficient хранится как справочная величина
       и повторно НЕ применяется.
     * Плитный материал: норма детали = доля листа по площади
       (сумма по карте раскроя = ровно 1 лист), см. v_detail_norm.
     * Кромка: считается автоматически через fn_edge_norm. Строка
       Consumption_rate с PK_Detail и PK_Edge_banding_consumption_rate
       задаёт связь «деталь → кромочный материал».
     * Крепёж задаётся только на уровне сборочной единицы
       (на одну единицу; умножается на количество вхождений).
     * Бизнес-правила вынесены в БД (триггеры, циклы, ветвления).
       Нарушение правила = исключение с кодом BR001. Правила согласованы
       с серверной частью: утверждённые документы можно править, но они
       возвращаются в «Черновик»; вернуть статус можно только в «Черновик».
   ===================================================================== */

-- ============ 1. ОЧИСТКА ============
DROP VIEW IF EXISTS v_layout_list, v_norm_data_check, v_kim, v_detail_norm CASCADE;

DROP PROCEDURE IF EXISTS pr_approve_cutting_layout(integer);
DROP FUNCTION IF EXISTS fn_purchase_plan(integer);
DROP FUNCTION IF EXISTS fn_validate_cutting_layout(integer);
DROP FUNCTION IF EXISTS fn_unit_multiplier(integer);
DROP FUNCTION IF EXISTS fn_check_inn(text);
DROP FUNCTION IF EXISTS trg_supplier(), trg_cutting_layout(), trg_cutting_position(),
  trg_consumption_rate_biu(), trg_consumption_rate_bd(),
  trg_program(), trg_program_item() CASCADE;   -- CASCADE: снимает и сами триггеры
DROP FUNCTION IF EXISTS fn_completeness(integer);
DROP FUNCTION IF EXISTS fn_edge_calc(integer, integer);
DROP FUNCTION IF EXISTS fn_kim(integer, numeric);
DROP FUNCTION IF EXISTS fn_layout_check(integer, integer, jsonb);
DROP FUNCTION IF EXISTS fn_layout_positions(integer);
DROP FUNCTION IF EXISTS fn_layouts(integer, integer, integer);
DROP FUNCTION IF EXISTS fn_program_requirements(integer);
DROP FUNCTION IF EXISTS fn_limit_card(integer, numeric);
DROP FUNCTION IF EXISTS fn_summary_sheet(integer);
DROP FUNCTION IF EXISTS fn_product_kim(integer);
DROP FUNCTION IF EXISTS fn_summary_total(integer);
DROP FUNCTION IF EXISTS fn_summary_rows(integer);
DROP FUNCTION IF EXISTS fn_product_cost(integer);
DROP FUNCTION IF EXISTS fn_summary_norm(integer);
DROP FUNCTION IF EXISTS fn_edge_norm(integer, integer);
DROP PROCEDURE IF EXISTS pr_calc_requirements(integer);
DROP PROCEDURE IF EXISTS pr_consolidate_norms(integer);
DROP PROCEDURE IF EXISTS pr_refresh_sheet_norms();

DROP TABLE IF EXISTS "Material_requirements", "Production_program_item",
"Production_program", "Suppliers_price_for_the_material", "Consumption_rate",
"Cutting_layout_position", "Cutting_layout", "Detail", "Assembly_unit",
"Employee", "Edge_banding_consumption_rate", "Material", "Finished_product",
"Supplier", "Document_status", "Subdivision", "Job_title", "Edge_type",
"Tile_format", "Material_texture", "Color_of_material", "Units_of_measurement",
"Type_material" CASCADE;

-- ============ 2. ТАБЛИЦЫ ============
CREATE TABLE "Type_material" (
  "PK_Type_material" Serial NOT NULL,
  "Name" Character varying(20),
  "Description" Character varying(150)
);

CREATE TABLE "Units_of_measurement" (
  "PK_Units_of_measurement" Serial NOT NULL,
  "Name" Character varying(20),
  "Description" Character varying(150)
);

CREATE TABLE "Color_of_material" (
  "PK_Color_of_material" Serial NOT NULL,
  "Name" Character varying(20),
  "Description" Character varying(150)
);

CREATE TABLE "Material_texture" (
  "PK_Material_texture" Serial NOT NULL,
  "Name" Character varying(20),
  "Description" Character varying(150)
);

CREATE TABLE "Tile_format" (
  "PK_Tile_format" Serial NOT NULL,
  "Name" Character varying(20),
  "Length" Integer,
  "Width" Integer
);

CREATE TABLE "Material" (
  "PK_Material" Serial NOT NULL,
  "Material_code" Character varying(10),
  "Name" Character varying(20),
  "Thickness" Integer,
  "Sheet_area" Integer,
  "Roll_length" Integer,
  "Base_price" Numeric(12,2),
  "Current_balance" Integer,
  "PK_Type_material" Integer,
  "PK_Units_of_measurement" Integer,
  "PK_Color_of_material" Integer,
  "PK_Material_texture" Integer,
  "PK_Tile_format" Integer,
  "PK_Edge_type" Integer
);

CREATE TABLE "Edge_type" (
  "PK_Edge_type" Serial NOT NULL,
  "Name" Character varying(20),
  "Thickness" Numeric(4,1),
  "Description" Character varying(150)
);

CREATE TABLE "Edge_banding_consumption_rate" (
  "PK_Edge_banding_consumption_rate" Serial NOT NULL,
  "Roll_consumption_per_linear_meter_of_edge" Integer,
  "Loss_coefficient" Numeric,
  "Description" Character varying(150),
  "PK_Edge_type" Integer
);

CREATE TABLE "Finished_product" (
  "PK_Finished_product" Serial NOT NULL,
  "Cipher" Character varying(10),
  "Name" Character varying(20),
  "Description" Character varying(150),
  "Creation_date" Date
);

CREATE TABLE "Assembly_unit" (
  "PK_Assembly_unit" Serial NOT NULL,
  "Cipher" Character varying(10),
  "Name" Character varying(20),
  "Length" Integer,
  "Width" Integer,
  "Height" Integer,
  "Square" Integer,
  "Number_of_occurrences" Integer,
  "Description" Character varying(150),
  "PK_Finished_product" Integer,
  "FK_PK_Assembly_unit" Integer
);

CREATE TABLE "Detail" (
  "PK_Detail" Serial NOT NULL,
  "Cipher" Character varying(10),
  "Name" Character varying(20),
  "Length" Integer,
  "Width" Integer,
  "Height" Integer,
  "Square" Integer,
  "Length_of_edges_to_be_veneered" Integer,
  "Number_of_occurrences" Integer,
  "Creation_date" Date,
  "Description" Character varying(150),
  "PK_Assembly_unit" Integer,
  "PK_Material" Integer
);

CREATE TABLE "Job_title" (
  "PK_Job_title" Serial NOT NULL,
  "Name" Character varying(20),
  "Description" Character varying(150)
);

CREATE TABLE "Subdivision" (
  "PK_Subdivision" Serial NOT NULL,
  "Name" Character varying(20),
  "Description" Character varying(150)
);

CREATE TABLE "Employee" (
  "PK_Employee" Serial NOT NULL,
  "Surname" Character varying(30),
  "Name" Character varying(30),
  "Patronymic" Character varying(30),
  "Login" Character varying(20),
  "Password" Character varying(35),
  "Phone_number" Character varying(20),
  "PK_Job_title" Integer,
  "PK_Subdivision" Integer
);

CREATE TABLE "Document_status" (
  "PK_Document_status" Serial NOT NULL,
  "Name" Character varying(20),
  "Description" Character varying(150)
);

CREATE TABLE "Cutting_layout" (
  "PK_Cutting_layout" Serial NOT NULL,
  "Card_code" Character varying(20),
  "Number_of_parts_from_a_single_sheet" Integer,
  "Material_utilization_factor" Numeric,
  "Date_of_approval" Date,
  "Description_of_the_diagram" Character varying(150),
  "PK_Document_status" Integer,
  "PK_Material" Integer,
  "PK_Tile_format" Integer,
  "PK_Employee" Integer
);

CREATE TABLE "Cutting_layout_position" (
  "PK_Cutting_layout_position" Serial NOT NULL,
  "Item_number" Numeric,
  "Length" Integer,
  "Width" Integer,
  "Quantity" Integer,
  "Description" Character varying(150),
  "PK_Cutting_layout" Integer NOT NULL,
  "PK_Detail" Integer
);

CREATE TABLE "Consumption_rate" (
  "PK_Consumption_rate" Serial NOT NULL,
  "Consumption_code" Character varying(20),
  "Significance_of_the_norm" Numeric,
  "Loss_coefficient" Numeric,
  "Version" Character varying(25),
  "Date" Date,
  "Description" Character varying(150),
  "PK_Document_status" Integer,
  "PK_Detail" Integer,
  "PK_Assembly_unit" Integer,
  "PK_Finished_product" Integer,
  "PK_Material" Integer,
  "PK_Cutting_layout_position" Integer,
  "PK_Edge_banding_consumption_rate" Integer,
  "PK_Employee" Integer,
  "PK_Cutting_layout" Integer
);

CREATE TABLE "Supplier" (
  "PK_Supplier" Serial NOT NULL,
  "Name" Character varying(20),
  "INN" Character varying(20),
  "Phone_number" Character varying(20),
  "Address" Character varying(150)
);

CREATE TABLE "Suppliers_price_for_the_material" (
  "PK_Suppliers_price_for_the_material" Serial NOT NULL,
  "Price" Numeric(12,2),
  "As-of_date" Date,
  "Note" Character varying(150),
  "PK_Supplier" Integer NOT NULL,
  "PK_Material" Integer NOT NULL
);

CREATE TABLE "Production_program" (
  "PK_Production_program" Serial NOT NULL,
  "Program_code" Character varying(20),
  "Year" Integer,
  "Month" Integer,
  "Generation_date" Date,
  "Description" Character varying(150),
  "PK_Document_status" Integer,
  "PK_Employee" Integer
);

CREATE TABLE "Production_program_item" (
  "PK_Production_program_item" Serial NOT NULL,
  "Release_plan" Numeric,
  "Note" Character varying(150),
  "PK_Production_program" Integer NOT NULL,
  "PK_Finished_product" Integer NOT NULL
);

CREATE TABLE "Material_requirements" (
  "PK_Material_requirements" Serial NOT NULL,
  "Standard_quantity" Numeric,
  "Current_balance" Integer,
  "Required_quantity" Integer,
  "Calculation_date" Date,
  "Note" Character varying(150),
  "PK_Material" Integer NOT NULL,
  "PK_Production_program" Integer NOT NULL
);

-- ============ 3. ИНДЕКСЫ И ПЕРВИЧНЫЕ КЛЮЧИ ============
CREATE INDEX "IX_Relationship1" ON "Material" ("PK_Type_material");
CREATE INDEX "IX_Relationship67" ON "Material" ("PK_Units_of_measurement");
CREATE INDEX "IX_Relationship3" ON "Material" ("PK_Color_of_material");
CREATE INDEX "IX_Relationship2" ON "Material" ("PK_Material_texture");
CREATE INDEX "IX_Relationship5" ON "Material" ("PK_Tile_format");
CREATE INDEX "IX_Relationship4" ON "Material" ("PK_Edge_type");
ALTER TABLE "Material" ADD CONSTRAINT "PK_Material" PRIMARY KEY ("PK_Material");

CREATE INDEX "IX_Relationship11" ON "Edge_banding_consumption_rate" ("PK_Edge_type");
ALTER TABLE "Edge_banding_consumption_rate" ADD CONSTRAINT "PK_Edge_banding_consumption_rate" PRIMARY KEY ("PK_Edge_banding_consumption_rate");

ALTER TABLE "Type_material" ADD CONSTRAINT "PK_Type_material" PRIMARY KEY ("PK_Type_material");
ALTER TABLE "Units_of_measurement" ADD CONSTRAINT "PK_Units_of_measurement" PRIMARY KEY ("PK_Units_of_measurement");
ALTER TABLE "Color_of_material" ADD CONSTRAINT "PK_Color_of_material" PRIMARY KEY ("PK_Color_of_material");
ALTER TABLE "Material_texture" ADD CONSTRAINT "PK_Material_texture" PRIMARY KEY ("PK_Material_texture");
ALTER TABLE "Tile_format" ADD CONSTRAINT "PK_Tile_format" PRIMARY KEY ("PK_Tile_format");
ALTER TABLE "Edge_type" ADD CONSTRAINT "PK_Edge_type" PRIMARY KEY ("PK_Edge_type");
ALTER TABLE "Finished_product" ADD CONSTRAINT "PK_Finished_product" PRIMARY KEY ("PK_Finished_product");

CREATE INDEX "IX_Relationship6" ON "Assembly_unit" ("PK_Finished_product");
CREATE INDEX "IX_Relationship8" ON "Assembly_unit" ("FK_PK_Assembly_unit");
ALTER TABLE "Assembly_unit" ADD CONSTRAINT "PK_Assembly_unit" PRIMARY KEY ("PK_Assembly_unit");

CREATE INDEX "IX_Relationship7" ON "Detail" ("PK_Assembly_unit");
CREATE INDEX "IX_Relationship9" ON "Detail" ("PK_Material");
ALTER TABLE "Detail" ADD CONSTRAINT "PK_Detail" PRIMARY KEY ("PK_Detail");

ALTER TABLE "Job_title" ADD CONSTRAINT "PK_Job_title" PRIMARY KEY ("PK_Job_title");
ALTER TABLE "Subdivision" ADD CONSTRAINT "PK_Subdivision" PRIMARY KEY ("PK_Subdivision");

CREATE INDEX "IX_Relationship10" ON "Employee" ("PK_Job_title");
CREATE INDEX "IX_Relationship52" ON "Employee" ("PK_Subdivision");
ALTER TABLE "Employee" ADD CONSTRAINT "PK_Employee" PRIMARY KEY ("PK_Employee");

ALTER TABLE "Document_status" ADD CONSTRAINT "PK_Document_status" PRIMARY KEY ("PK_Document_status");

CREATE INDEX "IX_Relationship12" ON "Cutting_layout" ("PK_Document_status");
CREATE INDEX "IX_Relationship13" ON "Cutting_layout" ("PK_Material");
CREATE INDEX "IX_Relationship14" ON "Cutting_layout" ("PK_Tile_format");
CREATE INDEX "IX_Relationship15" ON "Cutting_layout" ("PK_Employee");
ALTER TABLE "Cutting_layout" ADD CONSTRAINT "PK_Cutting_layout" PRIMARY KEY ("PK_Cutting_layout");

CREATE INDEX "IX_Relationship17" ON "Cutting_layout_position" ("PK_Detail");
ALTER TABLE "Cutting_layout_position" ADD CONSTRAINT "PK_Cutting_layout_position" PRIMARY KEY ("PK_Cutting_layout_position", "PK_Cutting_layout");

CREATE INDEX "IX_Relationship18" ON "Consumption_rate" ("PK_Document_status");
CREATE INDEX "IX_Relationship19" ON "Consumption_rate" ("PK_Detail");
CREATE INDEX "IX_Relationship20" ON "Consumption_rate" ("PK_Assembly_unit");
CREATE INDEX "IX_Relationship21" ON "Consumption_rate" ("PK_Finished_product");
CREATE INDEX "IX_Relationship22" ON "Consumption_rate" ("PK_Material");
CREATE INDEX "IX_Relationship23" ON "Consumption_rate" ("PK_Cutting_layout_position", "PK_Cutting_layout");
CREATE INDEX "IX_Relationship24" ON "Consumption_rate" ("PK_Edge_banding_consumption_rate");
CREATE INDEX "IX_Relationship25" ON "Consumption_rate" ("PK_Employee");
ALTER TABLE "Consumption_rate" ADD CONSTRAINT "PK_Consumption_rate" PRIMARY KEY ("PK_Consumption_rate");

ALTER TABLE "Supplier" ADD CONSTRAINT "PK_Supplier" PRIMARY KEY ("PK_Supplier");
ALTER TABLE "Suppliers_price_for_the_material" ADD CONSTRAINT "PK_Suppliers_price_for_the_material" PRIMARY KEY ("PK_Suppliers_price_for_the_material", "PK_Supplier", "PK_Material");

CREATE INDEX "IX_Relationship28" ON "Production_program" ("PK_Document_status");
CREATE INDEX "IX_Relationship29" ON "Production_program" ("PK_Employee");
ALTER TABLE "Production_program" ADD CONSTRAINT "PK_Production_program" PRIMARY KEY ("PK_Production_program");
ALTER TABLE "Production_program_item" ADD CONSTRAINT "PK_Production_program_item" PRIMARY KEY ("PK_Production_program_item", "PK_Production_program", "PK_Finished_product");
ALTER TABLE "Material_requirements" ADD CONSTRAINT "PK_Material_requirements" PRIMARY KEY ("PK_Material_requirements", "PK_Production_program", "PK_Material");

-- ============ 4. ВНЕШНИЕ КЛЮЧИ ============
ALTER TABLE "Material" ADD CONSTRAINT "классифицирует" FOREIGN KEY ("PK_Type_material") REFERENCES "Type_material" ("PK_Type_material") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Material" ADD CONSTRAINT "измеряет" FOREIGN KEY ("PK_Units_of_measurement") REFERENCES "Units_of_measurement" ("PK_Units_of_measurement") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Material" ADD CONSTRAINT "окрашивает" FOREIGN KEY ("PK_Color_of_material") REFERENCES "Color_of_material" ("PK_Color_of_material") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Material" ADD CONSTRAINT "декорирует" FOREIGN KEY ("PK_Material_texture") REFERENCES "Material_texture" ("PK_Material_texture") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Material" ADD CONSTRAINT "калибрует" FOREIGN KEY ("PK_Tile_format") REFERENCES "Tile_format" ("PK_Tile_format") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Material" ADD CONSTRAINT "окантовывает" FOREIGN KEY ("PK_Edge_type") REFERENCES "Edge_type" ("PK_Edge_type") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Edge_banding_consumption_rate" ADD CONSTRAINT "нормирует" FOREIGN KEY ("PK_Edge_type") REFERENCES "Edge_type" ("PK_Edge_type") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Assembly_unit" ADD CONSTRAINT "включает" FOREIGN KEY ("PK_Finished_product") REFERENCES "Finished_product" ("PK_Finished_product") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Detail" ADD CONSTRAINT "содержит" FOREIGN KEY ("PK_Assembly_unit") REFERENCES "Assembly_unit" ("PK_Assembly_unit") ON DELETE NO ACTION ON UPDATE NO ACTION;
ALTER TABLE "Assembly_unit" ADD CONSTRAINT "группирует" FOREIGN KEY ("FK_PK_Assembly_unit") REFERENCES "Assembly_unit" ("PK_Assembly_unit") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Detail" ADD CONSTRAINT "применяется" FOREIGN KEY ("PK_Material") REFERENCES "Material" ("PK_Material") ON DELETE NO ACTION ON UPDATE NO ACTION;
ALTER TABLE "Employee" ADD CONSTRAINT "назначается" FOREIGN KEY ("PK_Job_title") REFERENCES "Job_title" ("PK_Job_title") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Employee" ADD CONSTRAINT "входит" FOREIGN KEY ("PK_Subdivision") REFERENCES "Subdivision" ("PK_Subdivision") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Cutting_layout" ADD CONSTRAINT "фиксирует" FOREIGN KEY ("PK_Document_status") REFERENCES "Document_status" ("PK_Document_status") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Cutting_layout" ADD CONSTRAINT "раскраивается" FOREIGN KEY ("PK_Material") REFERENCES "Material" ("PK_Material") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Cutting_layout" ADD CONSTRAINT "определяет" FOREIGN KEY ("PK_Tile_format") REFERENCES "Tile_format" ("PK_Tile_format") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Cutting_layout" ADD CONSTRAINT "разрабатывает" FOREIGN KEY ("PK_Employee") REFERENCES "Employee" ("PK_Employee") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Cutting_layout_position" ADD CONSTRAINT "перечисляет" FOREIGN KEY ("PK_Cutting_layout") REFERENCES "Cutting_layout" ("PK_Cutting_layout") ON DELETE CASCADE ON UPDATE CASCADE;
ALTER TABLE "Cutting_layout_position" ADD CONSTRAINT "выкраивается" FOREIGN KEY ("PK_Detail") REFERENCES "Detail" ("PK_Detail") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Consumption_rate" ADD CONSTRAINT "согласовывает" FOREIGN KEY ("PK_Document_status") REFERENCES "Document_status" ("PK_Document_status") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Consumption_rate" ADD CONSTRAINT "учитывается" FOREIGN KEY ("PK_Detail") REFERENCES "Detail" ("PK_Detail") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Consumption_rate" ADD CONSTRAINT "специфицируется" FOREIGN KEY ("PK_Assembly_unit") REFERENCES "Assembly_unit" ("PK_Assembly_unit") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Consumption_rate" ADD CONSTRAINT "калькулируется" FOREIGN KEY ("PK_Finished_product") REFERENCES "Finished_product" ("PK_Finished_product") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Consumption_rate" ADD CONSTRAINT "расходуется" FOREIGN KEY ("PK_Material") REFERENCES "Material" ("PK_Material") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Consumption_rate" ADD CONSTRAINT "порождает" FOREIGN KEY ("PK_Cutting_layout_position", "PK_Cutting_layout") REFERENCES "Cutting_layout_position" ("PK_Cutting_layout_position", "PK_Cutting_layout") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Consumption_rate" ADD CONSTRAINT "уточняет" FOREIGN KEY ("PK_Edge_banding_consumption_rate") REFERENCES "Edge_banding_consumption_rate" ("PK_Edge_banding_consumption_rate") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Consumption_rate" ADD CONSTRAINT "утверждает" FOREIGN KEY ("PK_Employee") REFERENCES "Employee" ("PK_Employee") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Suppliers_price_for_the_material" ADD CONSTRAINT "предлагает" FOREIGN KEY ("PK_Supplier") REFERENCES "Supplier" ("PK_Supplier") ON DELETE CASCADE ON UPDATE CASCADE;
ALTER TABLE "Suppliers_price_for_the_material" ADD CONSTRAINT "оценивается" FOREIGN KEY ("PK_Material") REFERENCES "Material" ("PK_Material") ON DELETE CASCADE ON UPDATE CASCADE;
ALTER TABLE "Production_program" ADD CONSTRAINT "регистрирует" FOREIGN KEY ("PK_Document_status") REFERENCES "Document_status" ("PK_Document_status") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Production_program" ADD CONSTRAINT "формирует" FOREIGN KEY ("PK_Employee") REFERENCES "Employee" ("PK_Employee") ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "Production_program_item" ADD CONSTRAINT "планирует" FOREIGN KEY ("PK_Production_program") REFERENCES "Production_program" ("PK_Production_program") ON DELETE CASCADE ON UPDATE CASCADE;
ALTER TABLE "Production_program_item" ADD CONSTRAINT "производится" FOREIGN KEY ("PK_Finished_product") REFERENCES "Finished_product" ("PK_Finished_product") ON DELETE CASCADE ON UPDATE CASCADE;
ALTER TABLE "Material_requirements" ADD CONSTRAINT "требуется" FOREIGN KEY ("PK_Material") REFERENCES "Material" ("PK_Material") ON DELETE CASCADE ON UPDATE CASCADE;
ALTER TABLE "Material_requirements" ADD CONSTRAINT "обуславливает" FOREIGN KEY ("PK_Production_program") REFERENCES "Production_program" ("PK_Production_program") ON DELETE CASCADE ON UPDATE CASCADE;

-- ============ 5. ДАННЫЕ ============
INSERT INTO "Type_material" ("PK_Type_material", "Name", "Description") VALUES
(1, 'Плитный', 'ЛДСП, ДВП, фанера'),
(2, 'Кромочный', 'Кромка ПВХ, АБС'),
(3, 'Фурнитура', 'Крепёж, ручки, петли'),
(4, 'Вспомогательный', 'Клей, упаковка');

INSERT INTO "Units_of_measurement" ("PK_Units_of_measurement", "Name", "Description") VALUES
(1, 'лист', 'Плитный материал'),
(2, 'рулон', 'Кромочный материал'),
(3, 'шт', 'Штучные изделия'),
(4, 'комплект', 'Комплектующие'),
(5, 'кг', 'Килограммы'),
(6, 'пог. м', 'Погонный метр');

INSERT INTO "Color_of_material" ("PK_Color_of_material", "Name", "Description") VALUES
(1, 'Белый', 'RAL 9016'),
(2, 'Венге', 'Тёмно-коричневый'),
(3, 'Дуб сонома', 'Светлое дерево');

INSERT INTO "Material_texture" ("PK_Material_texture", "Name", "Description") VALUES
(1, 'Гладкая', 'Матовая поверхность'),
(2, 'Шагрень', 'Рельефная поверхность'),
(3, 'Древесная', 'Имитация дерева');

INSERT INTO "Tile_format" ("PK_Tile_format", "Name", "Length", "Width") VALUES
(1, 'ЛДСП 2750×1830', 2750, 1830),
(2, 'ЛДСП 2800×2070', 2800, 2070),
(3, 'ДВП 2745×1700', 2745, 1700);

INSERT INTO "Edge_type" ("PK_Edge_type", "Name", "Thickness", "Description") VALUES
(1, 'ПВХ 0.4 мм', 0.4, 'Тонкая кромка'),
(2, 'ПВХ 2.0 мм', 2.0, 'Толстая кромка');

INSERT INTO "Job_title" ("PK_Job_title", "Name", "Description") VALUES
(1, 'Технолог', 'Карты раскроя и нормы'),
(2, 'Нормировщик', 'Консолидация норм'),
(3, 'Экономист', 'Калькуляция'),
(4, 'Снабженец', 'Закупки'),
(5, 'Администратор', 'Управление системой');

INSERT INTO "Subdivision" ("PK_Subdivision", "Name", "Description") VALUES
(1, 'Техбюро', 'Технологическая документация'),
(2, 'ПЭО', 'Планово-экономический отдел'),
(3, 'ОМТС', 'Отдел снабжения'),
(4, 'ИТ-отдел', 'Техподдержка');

INSERT INTO "Document_status" ("PK_Document_status", "Name", "Description") VALUES
(1, 'Черновик', 'Документ в работе'),
(2, 'На согласовании', 'Отправлен на проверку'),
(3, 'Утверждён', 'Действующая версия'),
(4, 'Архив', 'Устаревшая версия');

INSERT INTO "Supplier" ("PK_Supplier", "Name", "INN", "Phone_number", "Address") VALUES
(1, 'ООО "Кроношпан"', '7701234560', '+7 (495) 123-45-67', 'Москва, ул. Промышленная, 10'),
(2, 'ООО "Латекс"', '5406234560', '+7 (383) 234-56-78', 'Новосибирск, ул. Заводская, 5'),
(3, 'ООО "Боярд"', '7709876545', '+7 (495) 987-65-43', 'Москва, ул. Мебельная, 15');

INSERT INTO "Finished_product" ("PK_Finished_product", "Cipher", "Name", "Description", "Creation_date") VALUES
(1, 'СТ-01', 'Стол письменный', 'Стол с двумя тумбами', '2026-01-15'),
(2, 'ШК-05', 'Шкаф для одежды', 'Двухстворчатый шкаф', '2026-01-20');

INSERT INTO "Material" ("PK_Material", "Material_code", "Name", "Thickness", "Sheet_area", "Roll_length", "Base_price", "Current_balance", "PK_Type_material", "PK_Units_of_measurement", "PK_Color_of_material", "PK_Material_texture", "PK_Tile_format", "PK_Edge_type") VALUES
(1, 'ЛДСП16Б', 'ЛДСП 16 Белый', 16, 5, NULL, 2500.00, 50, 1, 1, 1, 1, 1, NULL),
(2, 'ЛДСП16В', 'ЛДСП 16 Венге', 16, 5, NULL, 2800.00, 30, 1, 1, 2, 2, 1, NULL),
(3, 'КР04Б', 'Кромка ПВХ 0.4 Бел', NULL, NULL, 100, 350.00, 20, 2, 2, 1, 1, NULL, 1),
(4, 'КР20В', 'Кромка ПВХ 2.0 Венге', NULL, NULL, 100, 550.00, 15, 2, 2, 2, 2, NULL, 2),
(5, 'КОНФ750', 'Конфирмат 7×50', NULL, NULL, NULL, 3.50, 500, 3, 3, NULL, NULL, NULL, NULL),
(6, 'ШР3516', 'Шуруп 3.5×16', NULL, NULL, NULL, 1.20, 1000, 3, 3, NULL, NULL, NULL, NULL);

INSERT INTO "Edge_banding_consumption_rate" ("PK_Edge_banding_consumption_rate", "Roll_consumption_per_linear_meter_of_edge", "Loss_coefficient", "Description", "PK_Edge_type") VALUES
(1, 1, 1.05, 'Расход ПВХ 0.4 на 1 пог.м', 1),
(2, 1, 1.08, 'Расход ПВХ 2.0 на 1 пог.м', 2);

INSERT INTO "Employee" ("PK_Employee", "Surname", "Name", "Patronymic", "Login", "Password", "Phone_number", "PK_Job_title", "PK_Subdivision") VALUES
(1, 'Иванов', 'Иван', 'Иванович', 'ivanov', 'pass123', '+7 (913) 111-11-11', 1, 1),
(2, 'Петров', 'Пётр', 'Петрович', 'petrov', 'pass456', '+7 (913) 222-22-22', 2, 1),
(3, 'Сидорова', 'Мария', 'Сергеевна', 'sidorova', 'pass789', '+7 (913) 333-33-33', 3, 2);

-- Сборочные единицы. Левая и правая тумбы объединены в одну единицу «Тумба»
-- с Number_of_occurrences = 2 (раньше ТМБ-02 не имела деталей, и карта раскроя
-- на 2 тумбы «терялась» наполовину). Id 2 намеренно пропущен.
INSERT INTO "Assembly_unit" ("PK_Assembly_unit", "Cipher", "Name", "Length", "Width", "Height", "Square", "Number_of_occurrences", "Description", "PK_Finished_product", "FK_PK_Assembly_unit") VALUES
(1, 'ТМБ-01', 'Тумба', 500, 500, 750, 12500, 2, 'Тумба стола (2 шт: правая и левая)', 1, NULL),
(3, 'КРК-01', 'Каркас стола', 1200, 600, 100, 7200, 1, 'Каркас со столешницей', 1, NULL),
(4, 'КРП-05', 'Корпус шкафа', 2400, 600, 2200, 14400, 1, 'Корпус шкафа ШК-05', 2, NULL),
(5, 'СЕК-05', 'Секция полок', 2300, 400, 1200, 9200, 1, 'Секция с полками', 2, 4);

INSERT INTO "Cutting_layout" ("PK_Cutting_layout", "Card_code", "Number_of_parts_from_a_single_sheet", "Material_utilization_factor", "Date_of_approval", "Description_of_the_diagram", "PK_Document_status", "PK_Material", "PK_Tile_format", "PK_Employee") VALUES
(1, 'КР-001', 13, 0.72, '2026-02-01', 'Раскрой ЛДСП 16 белый: 4 боковины, 6 полок, 1 столешница, 2 царги', 3, 1, 1, 1),
(2, 'КР-002', 3, 0.86, '2026-02-01', 'Раскрой ЛДСП 16 венге: 2 боковины и 1 крышка', 3, 2, 1, 1),
(3, 'КР-003', 4, 0.84, '2026-02-01', 'Раскрой ЛДСП 16 венге: 1 дно и 3 полки', 3, 2, 1, 1);

INSERT INTO "Detail" ("PK_Detail", "Cipher", "Name", "Length", "Width", "Height", "Square", "Length_of_edges_to_be_veneered", "Number_of_occurrences", "Creation_date", "Description", "PK_Assembly_unit", "PK_Material") VALUES
(1, 'БК-01', 'Боковина', 750, 500, 16, 3750, 2000, 2, '2026-01-15', 'Боковина тумбы', 1, 1),
(2, 'ПЛ-01', 'Полка', 500, 400, 16, 2000, 500, 3, '2026-01-15', 'Полка в тумбу', 1, 1),
(3, 'СТ-01-С', 'Столешница', 1200, 600, 16, 7200, 3600, 1, '2026-01-15', 'Столешница стола', 3, 1),
(4, 'ЦР-01', 'Царга', 1000, 100, 16, 1000, 1000, 2, '2026-01-15', 'Царга стола', 3, 1),
(5, 'БК-05', 'Боковина шкафа', 2400, 600, 16, 14400, 4800, 2, '2026-01-20', 'Боковина корпуса', 4, 2),
(6, 'КР-05', 'Крышка шкафа', 2400, 600, 16, 14400, 2400, 1, '2026-01-20', 'Крышка шкафа', 4, 2),
(7, 'ДН-05', 'Дно шкафа', 2400, 600, 16, 14400, 0, 1, '2026-01-20', 'Дно шкафа', 4, 2),
(8, 'ПЛ-05', 'Полка шкафа', 2300, 400, 16, 9200, 2300, 3, '2026-01-20', 'Съемная полка', 5, 2);

INSERT INTO "Cutting_layout_position" ("PK_Cutting_layout_position", "Item_number", "Length", "Width", "Quantity", "Description", "PK_Cutting_layout", "PK_Detail") VALUES
(1, 1, 750, 500, 4, 'Боковина тумбы', 1, 1),
(2, 2, 500, 400, 6, 'Полка', 1, 2),
(3, 3, 1200, 600, 1, 'Столешница', 1, 3),
(4, 4, 1000, 100, 2, 'Царга', 1, 4),
(5, 1, 2400, 600, 2, 'Боковина шкафа', 2, 5),
(6, 2, 2400, 600, 1, 'Крышка шкафа', 2, 6),
(7, 1, 2400, 600, 1, 'Дно шкафа', 3, 7),
(8, 2, 2300, 400, 3, 'Полка шкафа', 3, 8);

-- Нормы. Сводные (продуктовые) нормы вручную не заводятся:
-- их формирует pr_consolidate_norms.

-- 1-8: подетальные нормы плитного материала = доля листа на 1 деталь
--      (значения совпадают с v_detail_norm; обновляются pr_refresh_sheet_norms)
INSERT INTO "Consumption_rate" ("PK_Consumption_rate", "Consumption_code", "Significance_of_the_norm", "Loss_coefficient", "Version", "Date", "Description", "PK_Document_status", "PK_Detail", "PK_Assembly_unit", "PK_Finished_product", "PK_Material", "PK_Cutting_layout_position", "PK_Edge_banding_consumption_rate", "PK_Employee", "PK_Cutting_layout") VALUES
(1, 'ПН-ЛДСП-БК',   0.103591, 1.00, 'v1.0', '2026-02-01', 'Доля листа ЛДСП белый на боковину',        3, 1, NULL, NULL, 1, 1, NULL, 1, 1),
(2, 'ПН-ЛДСП-ПЛ',   0.055249, 1.00, 'v1.0', '2026-02-01', 'Доля листа ЛДСП белый на полку',           3, 2, NULL, NULL, 1, 2, NULL, 1, 1),
(3, 'ПН-ЛДСП-СТ',   0.198895, 1.00, 'v1.0', '2026-02-01', 'Доля листа ЛДСП белый на столешницу',      3, 3, NULL, NULL, 1, 3, NULL, 1, 1),
(4, 'ПН-ЛДСП-ЦР',   0.027624, 1.00, 'v1.0', '2026-02-01', 'Доля листа ЛДСП белый на царгу',           3, 4, NULL, NULL, 1, 4, NULL, 1, 1),
(5, 'ПН-ЛДСП-БК05', 0.333333, 1.00, 'v1.0', '2026-02-01', 'Доля листа ЛДСП венге на боковину шкафа',  3, 5, NULL, NULL, 2, 5, NULL, 1, 2),
(6, 'ПН-ЛДСП-КР05', 0.333333, 1.00, 'v1.0', '2026-02-01', 'Доля листа ЛДСП венге на крышку',          3, 6, NULL, NULL, 2, 6, NULL, 1, 2),
(7, 'ПН-ЛДСП-ДН05', 0.342857, 1.00, 'v1.0', '2026-02-01', 'Доля листа ЛДСП венге на дно',             3, 7, NULL, NULL, 2, 7, NULL, 1, 3),
(8, 'ПН-ЛДСП-ПЛ05', 0.219048, 1.00, 'v1.0', '2026-02-01', 'Доля листа ЛДСП венге на полку шкафа',     3, 8, NULL, NULL, 2, 8, NULL, 1, 3);

-- 9-13: крепёж на сборочные единицы (на 1 единицу; количество вхождений
--       учитывается в fn_summary_norm). Дублей на уровне деталей нет.
INSERT INTO "Consumption_rate" ("PK_Consumption_rate", "Consumption_code", "Significance_of_the_norm", "Loss_coefficient", "Version", "Date", "Description", "PK_Document_status", "PK_Detail", "PK_Assembly_unit", "PK_Finished_product", "PK_Material", "PK_Cutting_layout_position", "PK_Edge_banding_consumption_rate", "PK_Employee", "PK_Cutting_layout") VALUES
(9,  'Н-КОНФ-ТМБ01', 16, 1.00, 'v1.0', '2026-02-01', '16 конфирматов на 1 тумбу',        3, NULL, 1, NULL, 5, NULL, NULL, 1, NULL),
(10, 'Н-ШР-ТМБ01',   12, 1.00, 'v1.0', '2026-02-01', '12 шурупов на 1 тумбу',           3, NULL, 1, NULL, 6, NULL, NULL, 1, NULL),
(11, 'Н-КОНФ-КРК01', 32, 1.00, 'v1.0', '2026-02-01', '32 конфирмата на каркас стола',   3, NULL, 3, NULL, 5, NULL, NULL, 1, NULL),
(12, 'Н-ШР-КРК01',   24, 1.00, 'v1.0', '2026-02-01', '24 шурупа на каркас стола',       3, NULL, 3, NULL, 6, NULL, NULL, 1, NULL),
(13, 'Н-КОНФ-КРП05', 40, 1.00, 'v1.0', '2026-02-01', '40 конфирматов на корпус шкафа',  3, NULL, 4, NULL, 5, NULL, NULL, 1, NULL);

-- 14-20: привязка «деталь → кромка». Значение нормы здесь справочное,
--        в расчёте используется fn_edge_norm (рулонов на 1 деталь).
INSERT INTO "Consumption_rate" ("PK_Consumption_rate", "Consumption_code", "Significance_of_the_norm", "Loss_coefficient", "Version", "Date", "Description", "PK_Document_status", "PK_Detail", "PK_Assembly_unit", "PK_Finished_product", "PK_Material", "PK_Cutting_layout_position", "PK_Edge_banding_consumption_rate", "PK_Employee", "PK_Cutting_layout") VALUES
(14, 'Н-КР04-БК01', 0.021,   1.05, 'v1.0', '2026-02-01', 'Кромка 0.4 на боковину (2 пог.м × 1.05 / 100)',       3, 1, NULL, NULL, 3, NULL, 1, 1, NULL),
(15, 'Н-КР04-ПЛ01', 0.00525, 1.05, 'v1.0', '2026-02-01', 'Кромка 0.4 на полку тумбы (0.5 пог.м × 1.05 / 100)',   3, 2, NULL, NULL, 3, NULL, 1, 1, NULL),
(16, 'Н-КР04-СТ01', 0.0378,  1.05, 'v1.0', '2026-02-01', 'Кромка 0.4 на столешницу (3.6 пог.м × 1.05 / 100)',   3, 3, NULL, NULL, 3, NULL, 1, 1, NULL),
(17, 'Н-КР04-ЦР01', 0.0105,  1.05, 'v1.0', '2026-02-01', 'Кромка 0.4 на царгу (1 пог.м × 1.05 / 100)',          3, 4, NULL, NULL, 3, NULL, 1, 1, NULL),
(18, 'Н-КР20-БК05', 0.05184, 1.08, 'v1.0', '2026-02-01', 'Кромка 2.0 на боковину шкафа (4.8 пог.м × 1.08 / 100)', 3, 5, NULL, NULL, 4, NULL, 2, 1, NULL),
(19, 'Н-КР20-КР05', 0.02592, 1.08, 'v1.0', '2026-02-01', 'Кромка 2.0 на крышку шкафа (2.4 пог.м × 1.08 / 100)',  3, 6, NULL, NULL, 4, NULL, 2, 1, NULL),
(20, 'Н-КР20-ПЛ05', 0.02484, 1.08, 'v1.0', '2026-02-01', 'Кромка 2.0 на полку шкафа (2.3 пог.м × 1.08 / 100)',   3, 8, NULL, NULL, 4, NULL, 2, 1, NULL);

-- Цены поставщиков
INSERT INTO "Suppliers_price_for_the_material" ("PK_Suppliers_price_for_the_material", "Price", "As-of_date", "Note", "PK_Supplier", "PK_Material") VALUES
(1, 2450.00, '2026-01-01', 'Опт Кроношпан', 1, 1),
(2, 2550.00, '2026-01-01', 'Опт Латекс', 2, 1),
(3, 2750.00, '2026-01-01', 'Опт Кроношпан', 1, 2),
(4, 2850.00, '2026-01-01', 'Опт Латекс', 2, 2),
(5, 3.20, '2026-01-01', 'Конфирмат, опт Боярд', 3, 5),
(6, 1.10, '2026-01-01', 'Шуруп, опт Боярд', 3, 6),
(7, 340.00, '2026-01-01', 'Кромка 0.4, опт Латекс', 2, 3),
(8, 520.00, '2026-01-01', 'Кромка 2.0, опт Латекс', 2, 4);

-- Производственная программа
INSERT INTO "Production_program" ("PK_Production_program", "Program_code", "Year", "Month", "Generation_date", "Description", "PK_Document_status", "PK_Employee") VALUES
(1, 'ПП-2026-02', 2026, 2, '2026-01-25', 'Программа на февраль 2026', 3, 3);

INSERT INTO "Production_program_item" ("PK_Production_program_item", "Release_plan", "Note", "PK_Production_program", "PK_Finished_product") VALUES
(1, 20.0, 'План 20 столов', 1, 1),
(2, 10.0, 'План 10 шкафов', 1, 2);

-- Таблица Material_requirements заполняется процедурой pr_calc_requirements.

-- ============ 6. СИНХРОНИЗАЦИЯ SEQUENCE ============
DO $$
DECLARE
  rec RECORD;
  seq_name text;
  max_id bigint;
BEGIN
  FOR rec IN
    SELECT c.table_name, c.column_name
    FROM information_schema.columns c
    WHERE c.table_schema = 'public'
      AND c.column_default LIKE 'nextval%'
  LOOP
    seq_name := pg_get_serial_sequence(quote_ident(rec.table_name), rec.column_name);
    IF seq_name IS NOT NULL THEN
      EXECUTE format('SELECT COALESCE(MAX(%I), 0) FROM %I',
                     rec.column_name, rec.table_name)
        INTO max_id;
      -- пустая таблица: следующий id будет 1; иначе max_id + 1
      PERFORM setval(seq_name, GREATEST(max_id, 1), max_id > 0);
    END IF;
  END LOOP;
END $$;

-- ============ 7. СЕРВЕРНАЯ ЧАСТЬ ============

-- Показатель 1: подетальная норма плитного материала (доля листа на 1 деталь).
-- Лист делится между деталями пропорционально площади, поэтому сумма
-- (норма × количество на карте) по каждой карте раскроя равна ровно 1 листу.
-- Учитываются только утверждённые карты.
CREATE OR REPLACE VIEW v_detail_norm AS
SELECT p."PK_Cutting_layout_position",
       p."PK_Detail",
       cl."PK_Material",
       cl."PK_Cutting_layout",
       (p."Length"::bigint * p."Width")
         / NULLIF(SUM(p."Length"::bigint * p."Width" * p."Quantity")
                  OVER (PARTITION BY p."PK_Cutting_layout"), 0)::numeric AS norm_sheet
FROM "Cutting_layout_position" p
JOIN "Cutting_layout" cl ON cl."PK_Cutting_layout" = p."PK_Cutting_layout"
WHERE cl."PK_Document_status" = 3;

-- Показатель 2: КИМ, %
CREATE OR REPLACE VIEW v_kim AS
SELECT cl."PK_Cutting_layout",
       cl."Card_code",
       ROUND(100.0 * SUM(p."Length"::bigint * p."Width" * p."Quantity")
             / NULLIF(tf."Length"::bigint * tf."Width", 0), 2) AS kim_percent
FROM "Cutting_layout" cl
JOIN "Cutting_layout_position" p ON p."PK_Cutting_layout" = cl."PK_Cutting_layout"
JOIN "Tile_format" tf ON tf."PK_Tile_format" = cl."PK_Tile_format"
GROUP BY cl."PK_Cutting_layout", cl."Card_code", tf."Length", tf."Width";

-- Контроль данных: плитные детали, которые «тихо» выпали бы из расчёта
-- (нет утверждённой карты) или были бы посчитаны дважды (несколько карт).
-- В исправной базе view возвращает 0 строк.
CREATE OR REPLACE VIEW v_norm_data_check AS
SELECT d."PK_Detail", d."Cipher", 'нет утверждённой карты раскроя'::text AS problem
FROM "Detail" d
JOIN "Material" m ON m."PK_Material" = d."PK_Material"
WHERE m."PK_Type_material" = 1
  AND NOT EXISTS (SELECT 1 FROM v_detail_norm dn WHERE dn."PK_Detail" = d."PK_Detail")
UNION ALL
SELECT d."PK_Detail", d."Cipher", 'деталь на нескольких утверждённых картах'::text
FROM "Detail" d
WHERE (SELECT COUNT(*) FROM v_detail_norm dn WHERE dn."PK_Detail" = d."PK_Detail") > 1;

-- Показатель 3: норма кромки (рулонов на 1 деталь)
CREATE OR REPLACE FUNCTION fn_edge_norm(p_detail integer, p_edge_material integer)
RETURNS numeric
LANGUAGE sql STABLE AS $$
  SELECT ROUND(
    (d."Length_of_edges_to_be_veneered" / 1000.0)
    * r."Roll_consumption_per_linear_meter_of_edge"
    * r."Loss_coefficient"
    / NULLIF(m."Roll_length", 0),
    6
  )
  FROM "Detail" d
  JOIN "Material" m ON m."PK_Material" = p_edge_material
  JOIN "Edge_banding_consumption_rate" r ON r."PK_Edge_type" = m."PK_Edge_type"
  WHERE d."PK_Detail" = p_detail
  ORDER BY r."PK_Edge_banding_consumption_rate"
  LIMIT 1;
$$;

-- Показатель 4: сводная норма (рекурсивный обход дерева изделия)
CREATE OR REPLACE FUNCTION fn_summary_norm(p_product integer)
RETURNS TABLE (pk_material integer, material_name varchar, norm numeric)
LANGUAGE sql STABLE AS $$
  WITH RECURSIVE tree AS (
    SELECT a."PK_Assembly_unit",
           COALESCE(a."Number_of_occurrences", 1)::numeric AS qty,
           1 AS depth
    FROM "Assembly_unit" a
    WHERE a."PK_Finished_product" = p_product
      AND a."FK_PK_Assembly_unit" IS NULL
    UNION ALL
    SELECT c."PK_Assembly_unit",
           t.qty * COALESCE(c."Number_of_occurrences", 1),
           t.depth + 1
    FROM "Assembly_unit" c
    JOIN tree t ON c."FK_PK_Assembly_unit" = t."PK_Assembly_unit"
    WHERE t.depth < 20            -- защита от циклов в данных
  ),
  parts AS (
    -- плитные материалы: подетальная норма (доля листа) из карты раскроя
    SELECT d."PK_Material" AS mat,
           dn.norm_sheet * COALESCE(d."Number_of_occurrences", 1) * tr.qty AS contrib
    FROM tree tr
    JOIN "Detail" d ON d."PK_Assembly_unit" = tr."PK_Assembly_unit"
    JOIN v_detail_norm dn ON dn."PK_Detail" = d."PK_Detail"
    UNION ALL
    -- кромка: расчёт по длине кромкуемых сторон (fn_edge_norm)
    SELECT cr."PK_Material",
           COALESCE(fn_edge_norm(d."PK_Detail", cr."PK_Material"), 0)
             * COALESCE(d."Number_of_occurrences", 1) * tr.qty
    FROM tree tr
    JOIN "Detail" d ON d."PK_Assembly_unit" = tr."PK_Assembly_unit"
    JOIN "Consumption_rate" cr ON cr."PK_Detail" = d."PK_Detail"
      AND cr."PK_Edge_banding_consumption_rate" IS NOT NULL
      AND cr."PK_Document_status" = 3
    UNION ALL
    -- прочие подетальные нормы (не раскрой и не кромка)
    SELECT cr."PK_Material",
           cr."Significance_of_the_norm" * COALESCE(d."Number_of_occurrences", 1) * tr.qty
    FROM tree tr
    JOIN "Detail" d ON d."PK_Assembly_unit" = tr."PK_Assembly_unit"
    JOIN "Consumption_rate" cr ON cr."PK_Detail" = d."PK_Detail"
      AND cr."PK_Cutting_layout_position" IS NULL
      AND cr."PK_Edge_banding_consumption_rate" IS NULL
      AND cr."PK_Document_status" = 3
    UNION ALL
    -- нормы уровня сборочной единицы (крепёж и т.п.)
    SELECT cr."PK_Material",
           cr."Significance_of_the_norm" * tr.qty
    FROM tree tr
    JOIN "Consumption_rate" cr ON cr."PK_Assembly_unit" = tr."PK_Assembly_unit"
      AND cr."PK_Detail" IS NULL
      AND cr."PK_Document_status" = 3
  )
  SELECT m."PK_Material", m."Name", ROUND(SUM(p.contrib), 6)
  FROM parts p
  JOIN "Material" m ON m."PK_Material" = p.mat
  GROUP BY m."PK_Material", m."Name";
$$;

-- Актуализация подетальных норм листа в Consumption_rate по картам раскроя:
-- существующие нормы обновляются, для позиций утверждённых карт без нормы
-- (например, для новой карты) норма создаётся.
CREATE OR REPLACE PROCEDURE pr_refresh_sheet_norms()
LANGUAGE plpgsql AS $$
DECLARE
  v_upd integer;
  v_ins integer;
BEGIN
  UPDATE "Consumption_rate" cr
  SET "Significance_of_the_norm" = ROUND(dn.norm_sheet, 6)
  FROM v_detail_norm dn
  WHERE cr."PK_Cutting_layout_position" = dn."PK_Cutting_layout_position"
    AND cr."PK_Cutting_layout"          = dn."PK_Cutting_layout"
    AND cr."PK_Document_status"         = 3
    AND cr."Significance_of_the_norm" IS DISTINCT FROM ROUND(dn.norm_sheet, 6);
  GET DIAGNOSTICS v_upd = ROW_COUNT;

  INSERT INTO "Consumption_rate"
    ("Consumption_code", "Significance_of_the_norm", "Loss_coefficient", "Version",
     "Date", "Description", "PK_Document_status", "PK_Detail", "PK_Material",
     "PK_Cutting_layout_position", "PK_Employee", "PK_Cutting_layout")
  SELECT left('ПН-' || cl."Card_code" || '-' || p."Item_number"::text, 20),
         ROUND(dn.norm_sheet, 6), 1.00, 'auto', CURRENT_DATE,
         'Доля листа по карте ' || cl."Card_code" || ', поз. ' || p."Item_number"::text,
         3, p."PK_Detail", dn."PK_Material",
         p."PK_Cutting_layout_position", cl."PK_Employee", p."PK_Cutting_layout"
  FROM v_detail_norm dn
  JOIN "Cutting_layout_position" p
    ON p."PK_Cutting_layout_position" = dn."PK_Cutting_layout_position"
   AND p."PK_Cutting_layout" = dn."PK_Cutting_layout"
  JOIN "Cutting_layout" cl ON cl."PK_Cutting_layout" = p."PK_Cutting_layout"
  WHERE NOT EXISTS (SELECT 1 FROM "Consumption_rate" cr
                    WHERE cr."PK_Cutting_layout_position" = p."PK_Cutting_layout_position"
                      AND cr."PK_Cutting_layout" = p."PK_Cutting_layout"
                      AND cr."PK_Document_status" = 3);
  GET DIAGNOSTICS v_ins = ROW_COUNT;

  RAISE NOTICE 'Нормы листа: обновлено %, создано %', v_upd, v_ins;
END $$;

-- Автоконсолидация сводных норм изделия.
-- Прежние утверждённые сводные нормы не удаляются, а переводятся в «Архив».
CREATE OR REPLACE PROCEDURE pr_consolidate_norms(p_product integer)
LANGUAGE plpgsql AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM "Finished_product"
                 WHERE "PK_Finished_product" = p_product) THEN
    RAISE EXCEPTION 'Изделие % не найдено', p_product;
  END IF;

  UPDATE "Consumption_rate"
  SET "PK_Document_status" = 4
  WHERE "PK_Finished_product" = p_product
    AND "PK_Detail" IS NULL
    AND "PK_Assembly_unit" IS NULL
    AND "PK_Document_status" = 3;

  INSERT INTO "Consumption_rate"
    ("Consumption_code", "Significance_of_the_norm", "Loss_coefficient",
     "Version", "Date", "Description", "PK_Document_status",
     "PK_Finished_product", "PK_Material")
  SELECT 'СвН-АВТО-' || m."Material_code",
         s.norm, 1.00,
         'auto',   -- метка: приложение по ней находит свежие нормы (calc.ts)
         CURRENT_DATE,
         'Автоматически консолидированная норма: ' || m."Name",
         3, p_product, s.pk_material
  FROM fn_summary_norm(p_product) s
  JOIN "Material" m ON m."PK_Material" = s.pk_material;
END $$;

-- Показатель 5: потребность на программу.
-- Округление вверх выполняется один раз — после суммирования по всем изделиям.
CREATE OR REPLACE PROCEDURE pr_calc_requirements(p_program integer)
LANGUAGE plpgsql AS $$
DECLARE
  rec record;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM "Production_program"
                 WHERE "PK_Production_program" = p_program) THEN
    RAISE EXCEPTION 'Производственная программа % не найдена', p_program;
  END IF;

  -- контроль: у каждого изделия программы должны находиться нормы
  FOR rec IN
    SELECT i."PK_Finished_product" AS pk, fp."Cipher"
    FROM "Production_program_item" i
    JOIN "Finished_product" fp ON fp."PK_Finished_product" = i."PK_Finished_product"
    WHERE i."PK_Production_program" = p_program
  LOOP
    IF NOT EXISTS (SELECT 1 FROM fn_summary_norm(rec.pk)) THEN
      RAISE WARNING 'Для изделия % не найдено ни одной нормы — потребность не посчитана', rec."Cipher";
    END IF;
  END LOOP;

  DELETE FROM "Material_requirements"
  WHERE "PK_Production_program" = p_program;

  INSERT INTO "Material_requirements"
    ("Standard_quantity", "Current_balance", "Required_quantity",
     "Calculation_date", "Note", "PK_Material", "PK_Production_program")
  SELECT t.standard, t.balance, GREATEST(0, t.standard - t.balance),
         CURRENT_DATE, 'Автоматический расчет', t.pk_material, p_program
  FROM (
    SELECT s.pk_material,
           CEIL(ROUND(SUM(s.norm * i."Release_plan"), 6)) AS standard,
           MAX(m."Current_balance") AS balance
    FROM "Production_program_item" i
    CROSS JOIN LATERAL fn_summary_norm(i."PK_Finished_product") s
    JOIN "Material" m ON m."PK_Material" = s.pk_material
    WHERE i."PK_Production_program" = p_program
    GROUP BY s.pk_material
  ) t;
END $$;

-- Калькуляция материальной себестоимости.
-- Цена: минимальная из прайсов поставщиков, иначе базовая цена материала.
CREATE OR REPLACE FUNCTION fn_product_cost(p_product integer)
RETURNS TABLE (material_name varchar, norm numeric, price numeric, cost numeric)
LANGUAGE sql STABLE AS $$
  SELECT s.material_name, s.norm, p.price, ROUND(s.norm * p.price, 2)
  FROM fn_summary_norm(p_product) s
  JOIN "Material" m ON m."PK_Material" = s.pk_material
  CROSS JOIN LATERAL (
    SELECT COALESCE(MIN(sp."Price"), m."Base_price") AS price
    FROM "Suppliers_price_for_the_material" sp
    WHERE sp."PK_Material" = s.pk_material
  ) p
  WHERE p.price IS NOT NULL;
$$;

-- =====================================================================
-- 7а. ЗАПРОСЫ ТЗ 1, 2, 3, 6
--     1) сводная норма расхода материалов на изделие;
--     2) потребность в материалах на производственную программу;
--     3) карта раскроя для материала и формата плиты;
--     6) детали изделия без подетальной нормы или карты раскроя.
--     Все вычисления (округления, стоимость, КИМ, лимиты, проверки карт
--     раскроя) выполняются в БД. Запросы 4 и 5 не реализуются.
-- =====================================================================

-- ---------- Запрос 1: сводная норма на изделие с ценой и стоимостью ----------
-- norm округляется до 4 знаков, стоимость считается от неокруглённой нормы.
CREATE OR REPLACE FUNCTION fn_summary_rows(p_product integer)
RETURNS TABLE (pk_material integer, code varchar, name varchar, norm numeric,
               unit varchar, type_name varchar, price numeric,
               price_source text, cost numeric)
LANGUAGE sql STABLE AS $$
  SELECT s.pk_material,
         m."Material_code",
         s.material_name,
         ROUND(s.norm, 4),
         u."Name",
         t."Name",
         COALESCE(sp.min_price, m."Base_price"),
         CASE WHEN sp.min_price IS NOT NULL THEN 'поставщик' ELSE 'базовая' END,
         CASE WHEN COALESCE(sp.min_price, m."Base_price") IS NOT NULL
              THEN ROUND(s.norm * COALESCE(sp.min_price, m."Base_price"), 2) END
  FROM fn_summary_norm(p_product) s
  JOIN "Material" m ON m."PK_Material" = s.pk_material
  LEFT JOIN "Units_of_measurement" u ON u."PK_Units_of_measurement" = m."PK_Units_of_measurement"
  LEFT JOIN "Type_material" t ON t."PK_Type_material" = m."PK_Type_material"
  LEFT JOIN LATERAL (
    SELECT MIN(x."Price") AS min_price
    FROM "Suppliers_price_for_the_material" x
    WHERE x."PK_Material" = m."PK_Material"
  ) sp ON TRUE
  ORDER BY m."PK_Type_material", s.material_name;
$$;

-- Итого материальная себестоимость изделия
CREATE OR REPLACE FUNCTION fn_summary_total(p_product integer)
RETURNS numeric
LANGUAGE sql STABLE AS $$
  SELECT COALESCE(ROUND(SUM(cost), 2), 0) FROM fn_summary_rows(p_product);
$$;

-- КИМ утверждённых карт раскроя, в которых есть детали изделия
CREATE OR REPLACE FUNCTION fn_product_kim(p_product integer)
RETURNS TABLE (id integer, code varchar, material_name varchar, kim numeric)
LANGUAGE sql STABLE AS $$
  SELECT cl."PK_Cutting_layout", cl."Card_code", m."Name", k.kim_percent
  FROM "Cutting_layout" cl
  JOIN "Material" m ON m."PK_Material" = cl."PK_Material"
  JOIN v_kim k ON k."PK_Cutting_layout" = cl."PK_Cutting_layout"
  WHERE cl."PK_Document_status" = 3
    AND EXISTS (
      SELECT 1
      FROM "Cutting_layout_position" p
      JOIN "Detail" d ON d."PK_Detail" = p."PK_Detail"
      JOIN "Assembly_unit" au ON au."PK_Assembly_unit" = d."PK_Assembly_unit"
      WHERE p."PK_Cutting_layout" = cl."PK_Cutting_layout"
        AND au."PK_Finished_product" = p_product)
  ORDER BY cl."Card_code";
$$;

-- Строки документа «Сводная ведомость норм»: норма + средний КИМ по материалу
CREATE OR REPLACE FUNCTION fn_summary_sheet(p_product integer)
RETURNS TABLE (n integer, name varchar, unit varchar, norm numeric, kim numeric)
LANGUAGE sql STABLE AS $$
  WITH k AS (
    SELECT cl."PK_Material" AS mat, ROUND(AVG(v.kim_percent), 1) AS kim
    FROM "Cutting_layout" cl
    JOIN v_kim v ON v."PK_Cutting_layout" = cl."PK_Cutting_layout"
    WHERE cl."PK_Document_status" = 3
      AND EXISTS (
        SELECT 1
        FROM "Cutting_layout_position" pos
        JOIN "Detail" d ON d."PK_Detail" = pos."PK_Detail"
        JOIN "Assembly_unit" au ON au."PK_Assembly_unit" = d."PK_Assembly_unit"
        WHERE pos."PK_Cutting_layout" = cl."PK_Cutting_layout"
          AND au."PK_Finished_product" = p_product)
    GROUP BY cl."PK_Material"
  )
  SELECT (ROW_NUMBER() OVER ())::integer, r.name, r.unit, r.norm, k.kim
  FROM fn_summary_rows(p_product) r
  LEFT JOIN k ON k.mat = r.pk_material;
$$;

-- Лимитно-заборная карта на партию.
-- Штучные единицы округляются вверх, остальные — до 3 знаков.
CREATE OR REPLACE FUNCTION fn_limit_card(p_product integer, p_batch numeric)
RETURNS TABLE (n integer, name varchar, unit varchar, "limit" numeric)
LANGUAGE plpgsql STABLE AS $$
BEGIN
  IF p_batch IS NULL OR p_batch <= 0 THEN
    RAISE EXCEPTION 'Размер партии должен быть больше нуля' USING ERRCODE = '22003';
  END IF;
  RETURN QUERY
  SELECT (ROW_NUMBER() OVER ())::integer, r.name, r.unit,
         CASE WHEN r.unit IN ('лист', 'шт', 'комплект', 'рулон')
              THEN CEIL(r.norm * p_batch - 0.000000001)
              ELSE ROUND(r.norm * p_batch, 3) END
  FROM fn_summary_rows(p_product) r;
END $$;

-- ---------- Запрос 2: потребность на программу (готовый результат) ----------
-- Сам расчёт — pr_calc_requirements; функция отдаёт строки с названиями.
CREATE OR REPLACE FUNCTION fn_program_requirements(p_program integer)
RETURNS TABLE ("PK_Material_requirements" integer, "Standard_quantity" numeric,
               "Current_balance" integer, "Required_quantity" integer,
               "Calculation_date" date, "Note" varchar, "PK_Material" integer,
               "PK_Production_program" integer,
               code varchar, material_name varchar, unit_name varchar)
LANGUAGE sql STABLE AS $$
  SELECT r."PK_Material_requirements", r."Standard_quantity", r."Current_balance",
         r."Required_quantity", r."Calculation_date", r."Note", r."PK_Material",
         r."PK_Production_program", m."Material_code", m."Name", u."Name"
  FROM "Material_requirements" r
  JOIN "Material" m ON m."PK_Material" = r."PK_Material"
  LEFT JOIN "Units_of_measurement" u ON u."PK_Units_of_measurement" = m."PK_Units_of_measurement"
  WHERE r."PK_Production_program" = p_program
  ORDER BY m."PK_Type_material", m."Name";
$$;

-- ---------- Запрос 3: карты раскроя по материалу и формату плиты ----------
CREATE OR REPLACE VIEW v_layout_list AS
SELECT cl.*,
       m."Name"  AS material_name,
       tf."Name" AS format_name,
       tf."Length" AS fmt_length,
       tf."Width"  AS fmt_width,
       ds."Name" AS status_name,
       concat_ws(' ', e."Surname", e."Name") AS author,
       COALESCE(u.used_area, 0)::bigint AS used_area,
       COALESCE(u.parts, 0)::integer    AS parts,
       CASE WHEN COALESCE(tf."Length", 0) > 0 AND COALESCE(tf."Width", 0) > 0
            THEN ROUND(100.0 * COALESCE(u.used_area, 0)
                       / (tf."Length"::bigint * tf."Width"), 2) END AS kim
FROM "Cutting_layout" cl
LEFT JOIN "Material" m ON m."PK_Material" = cl."PK_Material"
LEFT JOIN "Tile_format" tf ON tf."PK_Tile_format" = cl."PK_Tile_format"
LEFT JOIN "Document_status" ds ON ds."PK_Document_status" = cl."PK_Document_status"
LEFT JOIN "Employee" e ON e."PK_Employee" = cl."PK_Employee"
LEFT JOIN LATERAL (
  SELECT SUM(p."Length"::bigint * p."Width" * p."Quantity") AS used_area,
         SUM(p."Quantity") AS parts
  FROM "Cutting_layout_position" p
  WHERE p."PK_Cutting_layout" = cl."PK_Cutting_layout"
) u ON TRUE;

-- NULL в параметре = «не фильтровать»
CREATE OR REPLACE FUNCTION fn_layouts(p_material integer DEFAULT NULL,
                                      p_format integer DEFAULT NULL,
                                      p_status integer DEFAULT NULL)
RETURNS SETOF v_layout_list
LANGUAGE sql STABLE AS $$
  SELECT * FROM v_layout_list l
  WHERE (p_material IS NULL OR l."PK_Material" = p_material)
    AND (p_format   IS NULL OR l."PK_Tile_format" = p_format)
    AND (p_status   IS NULL OR l."PK_Document_status" = p_status)
  ORDER BY l."Card_code";
$$;

-- Позиции карты; norm — «1 / количество деталей из плиты»
CREATE OR REPLACE FUNCTION fn_layout_positions(p_layout integer)
RETURNS TABLE ("PK_Cutting_layout_position" integer, "Item_number" numeric,
               "Length" integer, "Width" integer, "Quantity" integer,
               "Description" varchar, "PK_Cutting_layout" integer, "PK_Detail" integer,
               detail_name varchar, detail_cipher varchar, norm numeric)
LANGUAGE sql STABLE AS $$
  SELECT p."PK_Cutting_layout_position", p."Item_number", p."Length", p."Width",
         p."Quantity", p."Description", p."PK_Cutting_layout", p."PK_Detail",
         d."Name", d."Cipher", 1.0 / NULLIF(p."Quantity", 0)
  FROM "Cutting_layout_position" p
  LEFT JOIN "Detail" d ON d."PK_Detail" = p."PK_Detail"
  WHERE p."PK_Cutting_layout" = p_layout
  ORDER BY p."Item_number", p."PK_Cutting_layout_position";
$$;

-- Проверка и итоги карты перед сохранением.
-- p_positions: [{"PK_Detail":1,"Length":750,"Width":500,"Quantity":4}, ...]
-- error <> NULL — текст ошибки; иначе used_area (мм²), parts, kim_factor (доля 0..1).
CREATE OR REPLACE FUNCTION fn_layout_check(p_format integer, p_material integer, p_positions jsonb)
RETURNS TABLE (error text, used_area bigint, parts integer, kim_factor numeric)
LANGUAGE plpgsql STABLE AS $$
DECLARE
  f_len integer; f_wid integer; m_type integer; found_m boolean;
  e jsonb; l integer; w integer; q integer;
  used bigint := 0; cnt integer := 0; bad text;
BEGIN
  SELECT "Length", "Width" INTO f_len, f_wid FROM "Tile_format" WHERE "PK_Tile_format" = p_format;
  SELECT "PK_Type_material", TRUE INTO m_type, found_m FROM "Material" WHERE "PK_Material" = p_material;
  IF f_len IS NULL OR NOT COALESCE(found_m, FALSE) THEN
    RETURN QUERY SELECT 'Материал или формат плиты не найдены.'::text, NULL::bigint, NULL::integer, NULL::numeric;
    RETURN;
  END IF;
  IF m_type IS DISTINCT FROM 1 THEN
    RETURN QUERY SELECT 'Карта раскроя составляется только для плитного материала.'::text, NULL::bigint, NULL::integer, NULL::numeric;
    RETURN;
  END IF;

  FOR e IN SELECT * FROM jsonb_array_elements(COALESCE(p_positions, '[]'::jsonb)) LOOP
    l := COALESCE((e->>'Length')::integer, 0);
    w := COALESCE((e->>'Width')::integer, 0);
    q := COALESCE((e->>'Quantity')::integer, 0);
    IF l <= 0 OR w <= 0 OR q <= 0 THEN
      RETURN QUERY SELECT 'Размеры и количество должны быть больше нуля.'::text, NULL::bigint, NULL::integer, NULL::numeric;
      RETURN;
    END IF;
    IF LEAST(l, w) > LEAST(f_len, f_wid) OR GREATEST(l, w) > GREATEST(f_len, f_wid) THEN
      RETURN QUERY SELECT format('Деталь %s×%s не помещается в плиту %s×%s.', l, w, f_len, f_wid),
                          NULL::bigint, NULL::integer, NULL::numeric;
      RETURN;
    END IF;
    used := used + l::bigint * w * q;
    cnt  := cnt + q;
  END LOOP;

  IF cnt = 0 THEN
    RETURN QUERY SELECT 'Добавьте в карту хотя бы одну деталь.'::text, NULL::bigint, NULL::integer, NULL::numeric;
    RETURN;
  END IF;
  IF used > f_len::bigint * f_wid THEN
    RETURN QUERY SELECT 'Суммарная площадь деталей больше площади плиты.'::text, NULL::bigint, NULL::integer, NULL::numeric;
    RETURN;
  END IF;

  SELECT d."Name" INTO bad
  FROM "Detail" d
  WHERE d."PK_Detail" IN (SELECT (x->>'PK_Detail')::integer
                          FROM jsonb_array_elements(p_positions) x
                          WHERE x->>'PK_Detail' IS NOT NULL)
    AND d."PK_Material" IS DISTINCT FROM p_material
  ORDER BY d."PK_Detail" LIMIT 1;
  IF bad IS NOT NULL THEN
    RETURN QUERY SELECT format('Деталь «%s» выполнена из другого материала.', bad),
                        NULL::bigint, NULL::integer, NULL::numeric;
    RETURN;
  END IF;

  RETURN QUERY SELECT NULL::text, used, cnt, ROUND(used::numeric / (f_len::bigint * f_wid), 4);
END $$;

-- КИМ «на лету» по формату плиты и занятой площади (мм²)
CREATE OR REPLACE FUNCTION fn_kim(p_format integer, p_area numeric)
RETURNS TABLE (kim numeric, sheet_area_m2 numeric)
LANGUAGE sql STABLE AS $$
  SELECT ROUND(100 * COALESCE(p_area, 0) / NULLIF(tf."Length"::bigint * tf."Width", 0), 2),
         ROUND(tf."Length"::bigint * tf."Width" / 1000000.0, 3)
  FROM "Tile_format" tf
  WHERE tf."PK_Tile_format" = p_format;
$$;

-- Норма кромки на деталь + найденный норматив (показатель 3 для интерфейса)
CREATE OR REPLACE FUNCTION fn_edge_calc(p_detail integer, p_material integer)
RETURNS TABLE (norm numeric, rate_id integer, loss numeric)
LANGUAGE sql STABLE AS $$
  SELECT fn_edge_norm(p_detail, p_material),
         r."PK_Edge_banding_consumption_rate",
         r."Loss_coefficient"
  FROM "Material" m
  JOIN "Edge_banding_consumption_rate" r ON r."PK_Edge_type" = m."PK_Edge_type"
  WHERE m."PK_Material" = p_material
  ORDER BY r."PK_Edge_banding_consumption_rate"
  LIMIT 1;
$$;

-- ---------- Запрос 6: детали без подетальной нормы или карты раскроя ----------
CREATE OR REPLACE FUNCTION fn_completeness(p_product integer DEFAULT NULL)
RETURNS TABLE (id integer, cipher varchar, name varchar, unit_name varchar,
               product_name varchar, product_cipher varchar, material_name varchar,
               is_sheet boolean, has_layout boolean, has_norm boolean)
LANGUAGE sql STABLE AS $$
  SELECT * FROM (
    SELECT d."PK_Detail", d."Cipher", d."Name", au."Name", fp."Name", fp."Cipher",
           m."Name", (m."PK_Type_material" = 1),
           EXISTS (SELECT 1 FROM "Cutting_layout_position" p
                   JOIN "Cutting_layout" cl ON cl."PK_Cutting_layout" = p."PK_Cutting_layout"
                   WHERE p."PK_Detail" = d."PK_Detail" AND cl."PK_Document_status" = 3),
           EXISTS (SELECT 1 FROM "Consumption_rate" cr
                   WHERE cr."PK_Detail" = d."PK_Detail" AND cr."PK_Document_status" = 3)
    FROM "Detail" d
    JOIN "Assembly_unit" au ON au."PK_Assembly_unit" = d."PK_Assembly_unit"
    JOIN "Finished_product" fp ON fp."PK_Finished_product" = au."PK_Finished_product"
    LEFT JOIN "Material" m ON m."PK_Material" = d."PK_Material"
    WHERE p_product IS NULL OR au."PK_Finished_product" = p_product
  ) x (id, cipher, name, unit_name, product_name, product_cipher, material_name,
       is_sheet, has_layout, has_norm)
  WHERE (x.is_sheet AND NOT x.has_layout) OR NOT x.has_norm
  ORDER BY x.product_cipher, x.cipher;
$$;

-- ---------------------------------------------------------------------
-- 7.2. Бизнес-правила на уровне БД (ветвления, циклы, триггеры)
-- ---------------------------------------------------------------------

-- Проверка ИНН (10 цифр — юрлицо, 12 — ИП/физлицо): контрольные цифры
CREATE OR REPLACE FUNCTION fn_check_inn(p_inn text)
RETURNS boolean
LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
  c10 int[] := ARRAY[2,4,10,3,5,9,4,6,8];
  c11 int[] := ARRAY[7,2,4,10,3,5,9,4,6,8];
  c12 int[] := ARRAY[3,7,2,4,10,3,5,9,4,6,8];
  v_sum int;
  i int;
BEGIN
  IF p_inn IS NULL OR p_inn !~ '^\d+$' OR length(p_inn) NOT IN (10, 12) THEN
    RETURN false;
  END IF;

  IF length(p_inn) = 10 THEN
    v_sum := 0;
    FOR i IN 1..9 LOOP
      v_sum := v_sum + substr(p_inn, i, 1)::int * c10[i];
    END LOOP;
    RETURN (v_sum % 11) % 10 = substr(p_inn, 10, 1)::int;
  END IF;

  v_sum := 0;
  FOR i IN 1..10 LOOP
    v_sum := v_sum + substr(p_inn, i, 1)::int * c11[i];
  END LOOP;
  IF (v_sum % 11) % 10 <> substr(p_inn, 11, 1)::int THEN
    RETURN false;
  END IF;

  v_sum := 0;
  FOR i IN 1..11 LOOP
    v_sum := v_sum + substr(p_inn, i, 1)::int * c12[i];
  END LOOP;
  RETURN (v_sum % 11) % 10 = substr(p_inn, 12, 1)::int;
END $$;

-- Сколько раз сборочная единица входит в одно изделие:
-- поднимаемся по дереву до корня и перемножаем Number_of_occurrences.
CREATE OR REPLACE FUNCTION fn_unit_multiplier(p_unit integer)
RETURNS numeric
LANGUAGE plpgsql STABLE AS $$
DECLARE
  v_mult  numeric := 1;
  v_cur   integer := p_unit;
  v_occ   integer;
  v_up    integer;
  v_depth integer := 0;
BEGIN
  WHILE v_cur IS NOT NULL LOOP
    v_depth := v_depth + 1;
    IF v_depth > 20 THEN
      RAISE EXCEPTION 'Цикл в дереве сборочных единиц (узел %)', p_unit
        USING ERRCODE = 'BR001';
    END IF;

    SELECT COALESCE(a."Number_of_occurrences", 1), a."FK_PK_Assembly_unit"
      INTO v_occ, v_up
    FROM "Assembly_unit" a
    WHERE a."PK_Assembly_unit" = v_cur;

    IF NOT FOUND THEN
      RETURN NULL;               -- сборочной единицы нет
    END IF;

    v_mult := v_mult * v_occ;
    v_cur  := v_up;
  END LOOP;
  RETURN v_mult;
END $$;

-- Полная проверка карты раскроя перед утверждением.
-- Возвращает по строке на каждую найденную проблему (пусто = карта корректна).
CREATE OR REPLACE FUNCTION fn_validate_cutting_layout(p_layout integer)
RETURNS TABLE (item_number numeric, problem text)
LANGUAGE plpgsql STABLE AS $$
DECLARE
  cl    record;
  tf    record;
  pos   record;
  v_need   numeric;
  v_total  bigint := 0;
  v_count  integer := 0;
BEGIN
  SELECT * INTO cl FROM "Cutting_layout" WHERE "PK_Cutting_layout" = p_layout;
  IF NOT FOUND THEN
    item_number := NULL; problem := 'Карта раскроя не найдена'; RETURN NEXT; RETURN;
  END IF;

  SELECT * INTO tf FROM "Tile_format" WHERE "PK_Tile_format" = cl."PK_Tile_format";
  IF NOT FOUND THEN
    item_number := NULL; problem := 'Не задан формат листа'; RETURN NEXT; RETURN;
  END IF;

  FOR pos IN
    SELECT p.*, d."Cipher", d."Length" AS d_len, d."Width" AS d_wid,
           d."PK_Material" AS d_mat, d."Number_of_occurrences" AS d_occ,
           d."PK_Assembly_unit" AS d_unit
    FROM "Cutting_layout_position" p
    LEFT JOIN "Detail" d ON d."PK_Detail" = p."PK_Detail"
    WHERE p."PK_Cutting_layout" = p_layout
    ORDER BY p."Item_number"
  LOOP
    v_count := v_count + 1;
    v_total := v_total + pos."Length"::bigint * pos."Width" * pos."Quantity";

    IF pos."PK_Detail" IS NULL THEN
      item_number := pos."Item_number"; problem := 'Не указана деталь'; RETURN NEXT;
      CONTINUE;                  -- остальные проверки без детали бессмысленны
    END IF;

    IF pos.d_mat IS DISTINCT FROM cl."PK_Material" THEN
      item_number := pos."Item_number";
      problem := 'Материал детали ' || pos."Cipher" || ' не совпадает с материалом карты';
      RETURN NEXT;
    END IF;

    IF NOT ((pos."Length" = pos.d_len AND pos."Width" = pos.d_wid)
         OR (pos."Length" = pos.d_wid AND pos."Width" = pos.d_len)) THEN
      item_number := pos."Item_number";
      problem := 'Размер на карте не совпадает с размером детали ' || pos."Cipher";
      RETURN NEXT;
    END IF;

    IF NOT ((pos."Length" <= tf."Length" AND pos."Width" <= tf."Width")
         OR (pos."Length" <= tf."Width"  AND pos."Width" <= tf."Length")) THEN
      item_number := pos."Item_number";
      problem := 'Деталь ' || pos."Cipher" || ' не помещается на лист';
      RETURN NEXT;
    END IF;

    -- сколько таких деталей нужно на одно изделие
    v_need := COALESCE(pos.d_occ, 1) * fn_unit_multiplier(pos.d_unit);
    IF pos."Quantity" IS DISTINCT FROM v_need THEN
      item_number := pos."Item_number";
      problem := 'Деталь ' || pos."Cipher" || ': на карте ' || COALESCE(pos."Quantity"::text, 'NULL')
                 || ' шт, по составу изделия нужно ' || v_need::text;
      RETURN NEXT;
    END IF;
  END LOOP;

  IF v_count = 0 THEN
    item_number := NULL; problem := 'В карте нет позиций'; RETURN NEXT;
  ELSIF v_total > tf."Length"::bigint * tf."Width" THEN
    item_number := NULL; problem := 'Суммарная площадь деталей больше площади листа (КИМ > 100%)';
    RETURN NEXT;
  END IF;
END $$;

-- Триггер: поставщик (ИНН, название, дубли)
CREATE OR REPLACE FUNCTION trg_supplier() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF NEW."Name" IS NULL OR btrim(NEW."Name") = '' THEN
    RAISE EXCEPTION 'Название поставщика не может быть пустым' USING ERRCODE = 'BR001';
  END IF;

  IF NOT fn_check_inn(NEW."INN") THEN
    RAISE EXCEPTION 'Некорректный ИНН поставщика: %', COALESCE(NEW."INN", 'NULL')
      USING ERRCODE = 'BR001', HINT = 'ИНН: 10 или 12 цифр с верной контрольной суммой';
  END IF;

  IF EXISTS (SELECT 1 FROM "Supplier" s
             WHERE s."INN" = NEW."INN" AND s."PK_Supplier" <> NEW."PK_Supplier") THEN
    RAISE EXCEPTION 'Поставщик с ИНН % уже существует', NEW."INN" USING ERRCODE = 'BR001';
  END IF;
  RETURN NEW;
END $$;

-- Триггер: позиции карты раскроя.
-- Согласовано с приложением: изменение позиций утверждённой карты не блокируется,
-- а возвращает карту (и порождённые ею нормы) в «Черновик»; деталь и совпадение
-- размера с деталью проверяются при утверждении (fn_validate_cutting_layout).
CREATE OR REPLACE FUNCTION trg_cutting_position() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  v_layout integer;
  cl       record;
  tf       record;
  d        record;
  v_cipher text := '(не указана)';
  v_other  bigint;
BEGIN
  IF TG_OP = 'DELETE' THEN v_layout := OLD."PK_Cutting_layout";
  ELSE v_layout := NEW."PK_Cutting_layout"; END IF;

  SELECT * INTO cl FROM "Cutting_layout" WHERE "PK_Cutting_layout" = v_layout;
  IF NOT FOUND THEN                       -- карта удаляется каскадом
    IF TG_OP = 'DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
  END IF;

  IF cl."PK_Document_status" = 3 THEN
    UPDATE "Cutting_layout"
    SET "PK_Document_status" = 1, "Date_of_approval" = NULL
    WHERE "PK_Cutting_layout" = v_layout;
    UPDATE "Consumption_rate" SET "PK_Document_status" = 1
    WHERE "PK_Cutting_layout" = v_layout
      AND "PK_Cutting_layout_position" IS NOT NULL
      AND "PK_Document_status" = 3;
    RAISE NOTICE 'Карта %: позиции изменены, карта возвращена в «Черновик»', cl."Card_code";
  END IF;

  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;

  IF COALESCE(NEW."Quantity", 0) < 1 THEN
    RAISE EXCEPTION 'Количество деталей в позиции должно быть не меньше 1' USING ERRCODE = 'BR001';
  END IF;
  IF COALESCE(NEW."Length", 0) <= 0 OR COALESCE(NEW."Width", 0) <= 0 THEN
    RAISE EXCEPTION 'Размеры детали на карте должны быть положительными' USING ERRCODE = 'BR001';
  END IF;

  IF NEW."PK_Detail" IS NOT NULL THEN
    SELECT * INTO d FROM "Detail" WHERE "PK_Detail" = NEW."PK_Detail";
    v_cipher := d."Cipher";
    IF d."PK_Material" IS DISTINCT FROM cl."PK_Material" THEN
      RAISE EXCEPTION 'Деталь % выполнена из другого материала, чем карта %',
        d."Cipher", cl."Card_code" USING ERRCODE = 'BR001';
    END IF;
  END IF;

  SELECT * INTO tf FROM "Tile_format" WHERE "PK_Tile_format" = cl."PK_Tile_format";
  IF FOUND THEN
    IF NOT ((NEW."Length" <= tf."Length" AND NEW."Width" <= tf."Width")
         OR (NEW."Length" <= tf."Width"  AND NEW."Width" <= tf."Length")) THEN
      RAISE EXCEPTION 'Деталь % не помещается на лист %', v_cipher, tf."Name"
        USING ERRCODE = 'BR001';
    END IF;

    SELECT COALESCE(SUM(p."Length"::bigint * p."Width" * p."Quantity"), 0) INTO v_other
    FROM "Cutting_layout_position" p
    WHERE p."PK_Cutting_layout" = v_layout
      AND p."PK_Cutting_layout_position" IS DISTINCT FROM NEW."PK_Cutting_layout_position";

    IF v_other + NEW."Length"::bigint * NEW."Width" * NEW."Quantity"
         > tf."Length"::bigint * tf."Width" THEN
      RAISE EXCEPTION 'Площадь деталей карты % превысит площадь листа', cl."Card_code"
        USING ERRCODE = 'BR001';
    END IF;
  END IF;

  RETURN NEW;
END $$;

-- Триггер: карта раскроя (жизненный цикл документа).
-- Вернуть статус можно только в «Черновик» (так работает правка документа в приложении).
CREATE OR REPLACE FUNCTION trg_cutting_layout() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  rec record;
  v_msg text;
BEGIN
  IF TG_OP = 'DELETE' THEN
    IF OLD."PK_Document_status" = 3 THEN
      RAISE EXCEPTION 'Утверждённую карту % удалять нельзя — переведите её в архив', OLD."Card_code"
        USING ERRCODE = 'BR001';
    END IF;
    RETURN OLD;
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF NEW."PK_Document_status" IS NULL THEN NEW."PK_Document_status" := 1; END IF;
    IF NEW."PK_Document_status" = 3 THEN
      RAISE EXCEPTION 'Новая карта не может быть сразу утверждённой' USING ERRCODE = 'BR001';
    END IF;
    RETURN NEW;
  END IF;

  -- UPDATE
  IF NEW."PK_Document_status" < OLD."PK_Document_status" AND NEW."PK_Document_status" <> 1 THEN
    RAISE EXCEPTION 'Статус карты можно вернуть только в «Черновик» (% → %)',
      OLD."PK_Document_status", NEW."PK_Document_status" USING ERRCODE = 'BR001';
  END IF;
  IF OLD."PK_Document_status" = 3 AND NEW."PK_Document_status" = 1 THEN
    NEW."Date_of_approval" := NULL;
  END IF;

  IF OLD."PK_Document_status" = 3 AND NEW."PK_Document_status" = 3
     AND (NEW."PK_Material" IS DISTINCT FROM OLD."PK_Material"
       OR NEW."PK_Tile_format" IS DISTINCT FROM OLD."PK_Tile_format") THEN
    RAISE EXCEPTION 'У утверждённой карты нельзя менять материал и формат листа'
      USING ERRCODE = 'BR001';
  END IF;

  -- переход в «Утверждён»: полная проверка, ошибки собираем в одно сообщение
  IF NEW."PK_Document_status" = 3 AND OLD."PK_Document_status" <> 3 THEN
    v_msg := '';
    FOR rec IN SELECT * FROM fn_validate_cutting_layout(NEW."PK_Cutting_layout") LOOP
      v_msg := v_msg || E'\n  - ' ||
               COALESCE('поз. ' || rec.item_number::text || ': ', '') || rec.problem;
    END LOOP;
    IF v_msg <> '' THEN
      RAISE EXCEPTION 'Карта % нельзя утвердить:%', NEW."Card_code", v_msg
        USING ERRCODE = 'BR001';
    END IF;
    NEW."Date_of_approval" := CURRENT_DATE;
  END IF;

  RETURN NEW;
END $$;

-- Триггер: нормы расхода (проверка до записи).
-- Архивная норма: значение, материал и потери менять нельзя, но её можно вернуть
-- в «Черновик»; служебные поля (версия, описание) обновляются свободно.
CREATE OR REPLACE FUNCTION trg_consumption_rate_biu() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  v_levels integer;
BEGIN
  v_levels := (NEW."PK_Detail" IS NOT NULL)::int
            + (NEW."PK_Assembly_unit" IS NOT NULL)::int
            + (NEW."PK_Finished_product" IS NOT NULL)::int;
  IF v_levels <> 1 THEN
    RAISE EXCEPTION 'Норма должна относиться ровно к одному уровню: деталь, сборочная единица или изделие'
      USING ERRCODE = 'BR001';
  END IF;

  IF NEW."PK_Material" IS NULL THEN
    RAISE EXCEPTION 'В норме не указан материал' USING ERRCODE = 'BR001';
  END IF;
  IF COALESCE(NEW."Significance_of_the_norm", -1) < 0 THEN
    RAISE EXCEPTION 'Значение нормы должно быть неотрицательным' USING ERRCODE = 'BR001';
  END IF;
  IF NEW."Loss_coefficient" IS NOT NULL AND NEW."Loss_coefficient" < 1 THEN
    RAISE EXCEPTION 'Коэффициент потерь не может быть меньше 1' USING ERRCODE = 'BR001';
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF NEW."PK_Document_status" IS NULL THEN NEW."PK_Document_status" := 1; END IF;
  ELSE
    IF OLD."PK_Document_status" = 4 AND NEW."PK_Document_status" = 4
       AND (NEW."Significance_of_the_norm" IS DISTINCT FROM OLD."Significance_of_the_norm"
         OR NEW."PK_Material"              IS DISTINCT FROM OLD."PK_Material"
         OR NEW."Loss_coefficient"         IS DISTINCT FROM OLD."Loss_coefficient") THEN
      RAISE EXCEPTION 'Норма % в архиве: значение и материал менять нельзя (верните её в черновик)',
        OLD."Consumption_code" USING ERRCODE = 'BR001';
    END IF;
    IF NEW."PK_Document_status" < OLD."PK_Document_status" AND NEW."PK_Document_status" <> 1 THEN
      RAISE EXCEPTION 'Статус нормы можно вернуть только в «Черновик» (% → %)',
        OLD."PK_Document_status", NEW."PK_Document_status" USING ERRCODE = 'BR001';
    END IF;
  END IF;

  -- при утверждении новой нормы прежняя действующая норма того же объекта уходит в архив
  IF NEW."PK_Document_status" = 3
     AND (TG_OP = 'INSERT' OR OLD."PK_Document_status" <> 3) THEN
    UPDATE "Consumption_rate" o
    SET "PK_Document_status" = 4
    WHERE o."PK_Consumption_rate" <> NEW."PK_Consumption_rate"
      AND o."PK_Document_status" = 3
      AND o."PK_Material" = NEW."PK_Material"
      AND o."PK_Detail"           IS NOT DISTINCT FROM NEW."PK_Detail"
      AND o."PK_Assembly_unit"    IS NOT DISTINCT FROM NEW."PK_Assembly_unit"
      AND o."PK_Finished_product" IS NOT DISTINCT FROM NEW."PK_Finished_product"
      AND o."PK_Cutting_layout_position" IS NOT DISTINCT FROM NEW."PK_Cutting_layout_position";
  END IF;

  RETURN NEW;
END $$;

-- Утверждённую норму удалять нельзя, кроме норм, порождённых позициями карты:
-- ими управляет сама карта (при её правке они пересоздаются).
CREATE OR REPLACE FUNCTION trg_consumption_rate_bd() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF OLD."PK_Document_status" = 3 AND OLD."PK_Cutting_layout_position" IS NULL THEN
    RAISE EXCEPTION 'Утверждённую норму % удалять нельзя — переведите её в архив',
      OLD."Consumption_code" USING ERRCODE = 'BR001';
  END IF;
  RETURN OLD;
END $$;

-- Триггеры: производственная программа и её строки
CREATE OR REPLACE FUNCTION trg_program() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF NEW."Month" IS NOT NULL AND NEW."Month" NOT BETWEEN 1 AND 12 THEN
    RAISE EXCEPTION 'Месяц программы должен быть от 1 до 12 (получено %)', NEW."Month"
      USING ERRCODE = 'BR001';
  END IF;
  IF NEW."Year" IS NOT NULL AND NEW."Year" NOT BETWEEN 2000 AND 2100 THEN
    RAISE EXCEPTION 'Год программы вне допустимого диапазона: %', NEW."Year" USING ERRCODE = 'BR001';
  END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION trg_program_item() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF COALESCE(NEW."Release_plan", 0) <= 0 THEN
    RAISE EXCEPTION 'План выпуска должен быть больше нуля' USING ERRCODE = 'BR001';
  END IF;
  IF EXISTS (SELECT 1 FROM "Production_program_item" i
             WHERE i."PK_Production_program" = NEW."PK_Production_program"
               AND i."PK_Finished_product"   = NEW."PK_Finished_product"
               AND i."PK_Production_program_item" <> NEW."PK_Production_program_item") THEN
    RAISE EXCEPTION 'Изделие уже есть в этой производственной программе' USING ERRCODE = 'BR001';
  END IF;
  RETURN NEW;
END $$;

CREATE TRIGGER t_supplier BEFORE INSERT OR UPDATE ON "Supplier"
  FOR EACH ROW EXECUTE FUNCTION trg_supplier();
CREATE TRIGGER t_cutting_layout BEFORE INSERT OR UPDATE OR DELETE ON "Cutting_layout"
  FOR EACH ROW EXECUTE FUNCTION trg_cutting_layout();
CREATE TRIGGER t_cutting_position BEFORE INSERT OR UPDATE OR DELETE ON "Cutting_layout_position"
  FOR EACH ROW EXECUTE FUNCTION trg_cutting_position();
CREATE TRIGGER t_consumption_rate_biu BEFORE INSERT OR UPDATE ON "Consumption_rate"
  FOR EACH ROW EXECUTE FUNCTION trg_consumption_rate_biu();
CREATE TRIGGER t_consumption_rate_bd BEFORE DELETE ON "Consumption_rate"
  FOR EACH ROW EXECUTE FUNCTION trg_consumption_rate_bd();
CREATE TRIGGER t_program BEFORE INSERT OR UPDATE ON "Production_program"
  FOR EACH ROW EXECUTE FUNCTION trg_program();
CREATE TRIGGER t_program_item BEFORE INSERT OR UPDATE ON "Production_program_item"
  FOR EACH ROW EXECUTE FUNCTION trg_program_item();

-- Утверждение карты раскроя: проверка (в триггере) + статус порождённых норм
-- + создание/обновление норм листа
CREATE OR REPLACE PROCEDURE pr_approve_cutting_layout(p_layout integer)
LANGUAGE plpgsql AS $$
DECLARE
  v_status integer;
BEGIN
  SELECT "PK_Document_status" INTO v_status
  FROM "Cutting_layout" WHERE "PK_Cutting_layout" = p_layout;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Карта раскроя % не найдена', p_layout USING ERRCODE = 'BR001';
  ELSIF v_status = 3 THEN
    RAISE NOTICE 'Карта % уже утверждена', p_layout;
    RETURN;
  ELSIF v_status = 4 THEN
    RAISE EXCEPTION 'Карта % в архиве, утвердить нельзя', p_layout USING ERRCODE = 'BR001';
  END IF;

  UPDATE "Cutting_layout" SET "PK_Document_status" = 3
  WHERE "PK_Cutting_layout" = p_layout;      -- проверку выполнит trg_cutting_layout

  UPDATE "Consumption_rate" SET "PK_Document_status" = 3, "Date" = CURRENT_DATE
  WHERE "PK_Cutting_layout" = p_layout
    AND "PK_Cutting_layout_position" IS NOT NULL
    AND "PK_Document_status" IN (1, 2);

  CALL pr_refresh_sheet_norms();
END $$;

-- План закупки на программу: по каждому дефицитному материалу цикл выбирает
-- самого дешёвого поставщика по его последней цене.
CREATE OR REPLACE FUNCTION fn_purchase_plan(p_program integer)
RETURNS TABLE (material_name varchar, shortage numeric, supplier_name varchar,
               price numeric, amount numeric, note text)
LANGUAGE plpgsql STABLE AS $$
DECLARE
  rec record;
  sp  record;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM "Material_requirements" WHERE "PK_Production_program" = p_program) THEN
    RAISE EXCEPTION 'Для программы % потребность не рассчитана (CALL pr_calc_requirements)', p_program
      USING ERRCODE = 'BR001';
  END IF;

  FOR rec IN
    SELECT m."PK_Material", m."Name", m."Base_price", mr."Required_quantity"
    FROM "Material_requirements" mr
    JOIN "Material" m ON m."PK_Material" = mr."PK_Material"
    WHERE mr."PK_Production_program" = p_program
      AND mr."Required_quantity" > 0
    ORDER BY m."Name"
  LOOP
    -- последняя цена каждого поставщика, из них — минимальная
    SELECT s."Name" AS sname, x."Price" AS sprice INTO sp
    FROM (
      SELECT DISTINCT ON (spm."PK_Supplier") spm."PK_Supplier", spm."Price"
      FROM "Suppliers_price_for_the_material" spm
      WHERE spm."PK_Material" = rec."PK_Material"
      ORDER BY spm."PK_Supplier", spm."As-of_date" DESC NULLS LAST
    ) x
    JOIN "Supplier" s ON s."PK_Supplier" = x."PK_Supplier"
    ORDER BY x."Price", s."Name"
    LIMIT 1;

    material_name := rec."Name";
    shortage      := rec."Required_quantity";

    IF FOUND THEN
      supplier_name := sp.sname;
      price         := sp.sprice;
      note          := 'лучшая цена среди поставщиков';
    ELSIF rec."Base_price" IS NOT NULL THEN
      supplier_name := NULL;
      price         := rec."Base_price";
      note          := 'нет прайса поставщика — взята базовая цена';
    ELSE
      supplier_name := NULL;
      price         := NULL;
      note          := 'нет цены';
    END IF;

    amount := ROUND(shortage * price, 2);
    RETURN NEXT;
  END LOOP;
END $$;

-- ============ 8. ДЕМО-ПРОГОН ============
CALL pr_refresh_sheet_norms();
CALL pr_consolidate_norms(1);
CALL pr_consolidate_norms(2);
CALL pr_calc_requirements(1);

-- Контроль данных (ожидается 0 строк)
SELECT * FROM v_norm_data_check;

-- КИМ по картам (показатель 2)
SELECT * FROM v_kim ORDER BY "Card_code";

-- Сводные нормы стола СТ-01 (показатель 4)
SELECT * FROM fn_summary_norm(1) ORDER BY pk_material;

-- Сводные нормы шкафа ШК-05
SELECT * FROM fn_summary_norm(2) ORDER BY pk_material;

-- Что консолидация записала в таблицу норм (действующие сводные нормы)
SELECT cr."Consumption_code", cr."Significance_of_the_norm", m."Name"
FROM "Consumption_rate" cr
JOIN "Material" m ON m."PK_Material" = cr."PK_Material"
WHERE cr."PK_Finished_product" IS NOT NULL
  AND cr."PK_Detail" IS NULL AND cr."PK_Assembly_unit" IS NULL
  AND cr."PK_Document_status" = 3
ORDER BY cr."PK_Consumption_rate";

-- Потребность на программу (показатель 5)
SELECT m."Name", mr."Standard_quantity", mr."Current_balance", mr."Required_quantity"
FROM "Material_requirements" mr
JOIN "Material" m ON m."PK_Material" = mr."PK_Material"
WHERE mr."PK_Production_program" = 1
ORDER BY m."Name";

-- Калькуляция себестоимости стола
SELECT *, SUM(cost) OVER () AS total FROM fn_product_cost(1);

-- Норма кромки на боковину (показатель 3): деталь 1, кромка 3
SELECT fn_edge_norm(1, 3) AS "Кромка на боковину тумбы";
SELECT fn_edge_norm(5, 4) AS "Кромка на боковину шкафа";

-- Проверка карт раскроя по составу изделия (ожидается 0 строк)
SELECT cl."Card_code", v.*
FROM "Cutting_layout" cl
CROSS JOIN LATERAL fn_validate_cutting_layout(cl."PK_Cutting_layout") v
ORDER BY cl."Card_code";

-- План закупки на программу 1 (цикл по дефицитным материалам)
SELECT * FROM fn_purchase_plan(1);

-- ---- Расчётные функции (раздел 7а) ----

-- Запрос 1: сводная норма с ценой и стоимостью + итог
SELECT *, SUM(cost) OVER () AS total FROM fn_summary_rows(1);
SELECT fn_summary_total(1) AS "Себестоимость стола";
SELECT * FROM fn_summary_sheet(2);
SELECT * FROM fn_limit_card(1, 5);

-- КИМ утверждённых карт, в которых есть детали стола
SELECT * FROM fn_product_kim(1);

-- Запрос 3: карты раскроя по материалу и формату; позиции карты
SELECT "Card_code", material_name, format_name, used_area, parts, kim FROM fn_layouts(2, 1, 3);
SELECT * FROM fn_layout_positions(1);
SELECT * FROM fn_kim(1, 3000000);
SELECT * FROM fn_layout_check(1, 1,
  '[{"PK_Detail":1,"Length":750,"Width":500,"Quantity":4},{"PK_Detail":3,"Length":1200,"Width":600,"Quantity":1}]'::jsonb);

-- Запрос 6: детали без нормы или карты раскроя
SELECT * FROM fn_completeness();

-- Потребность на программу в виде готовых строк
SELECT * FROM fn_program_requirements(1);

-- Норма кромки с найденным нормативом
SELECT * FROM fn_edge_calc(1, 3);

-- ============ 9. АВТОТЕСТЫ ТРИГГЕРОВ, ПРОЦЕДУР И РАСЧЁТНЫХ ФУНКЦИЙ ============
-- Тесты, ожидающие отказ, проверяют исключение BR001 на реальных данных.
-- Тесты, которые создают или меняют данные, идут во вложенных блоках и откатываются
-- (исключение TS001), поэтому состояние базы не меняется. Любой неожиданный
-- результат останавливает скрипт.
DO $$
DECLARE
  v_layout integer;
  v_status integer;
  v_cnt    integer;
  v_num    numeric;
  v_err    text;
BEGIN
  -- ---------- 1. отказы на реальных данных ----------
  BEGIN
    INSERT INTO "Supplier" ("Name", "INN") VALUES ('Тест', '1234567890');
    RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: неверный ИНН принят';
  EXCEPTION WHEN SQLSTATE 'BR001' THEN RAISE NOTICE 'OK 1: неверный ИНН отклонён (%)', SQLERRM; END;

  BEGIN
    INSERT INTO "Supplier" ("Name", "INN") VALUES ('Дубль', '7701234560');
    RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: дубль ИНН принят';
  EXCEPTION WHEN SQLSTATE 'BR001' THEN RAISE NOTICE 'OK 2: дубль ИНН отклонён'; END;

  BEGIN
    DELETE FROM "Cutting_layout" WHERE "PK_Cutting_layout" = 1;
    RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: удалена утверждённая карта';
  EXCEPTION WHEN SQLSTATE 'BR001' THEN RAISE NOTICE 'OK 3: удаление утверждённой карты запрещено'; END;

  BEGIN
    INSERT INTO "Consumption_rate" ("Consumption_code", "Significance_of_the_norm", "PK_Material",
                                    "PK_Detail", "PK_Assembly_unit")
    VALUES ('ТЕСТ', 1, 5, 1, 1);
    RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: норма с двумя уровнями принята';
  EXCEPTION WHEN SQLSTATE 'BR001' THEN RAISE NOTICE 'OK 4: норма с двумя уровнями отклонена'; END;

  BEGIN
    DELETE FROM "Consumption_rate" WHERE "PK_Consumption_rate" = 9;
    RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: удалена утверждённая норма';
  EXCEPTION WHEN SQLSTATE 'BR001' THEN RAISE NOTICE 'OK 5: удаление утверждённой нормы запрещено'; END;

  BEGIN
    UPDATE "Consumption_rate" SET "PK_Document_status" = 2 WHERE "PK_Consumption_rate" = 9;
    RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: статус нормы возвращён не в черновик';
  EXCEPTION WHEN SQLSTATE 'BR001' THEN RAISE NOTICE 'OK 6: возврат статуса нормы возможен только в черновик'; END;

  BEGIN
    INSERT INTO "Production_program" ("Program_code", "Year", "Month") VALUES ('ТЕСТ', 2026, 13);
    RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: месяц 13 принят';
  EXCEPTION WHEN SQLSTATE 'BR001' THEN RAISE NOTICE 'OK 7: месяц 13 отклонён'; END;

  BEGIN
    INSERT INTO "Production_program_item" ("Release_plan", "PK_Production_program", "PK_Finished_product")
    VALUES (0, 1, 1);
    RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: нулевой план принят';
  EXCEPTION WHEN SQLSTATE 'BR001' THEN RAISE NOTICE 'OK 8: нулевой план отклонён'; END;

  BEGIN
    INSERT INTO "Production_program_item" ("Release_plan", "PK_Production_program", "PK_Finished_product")
    VALUES (5, 1, 1);
    RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: дубль изделия в программе принят';
  EXCEPTION WHEN SQLSTATE 'BR001' THEN RAISE NOTICE 'OK 9: дубль изделия в программе отклонён'; END;

  -- ---------- 2. жизненный цикл карты раскроя (откатывается) ----------
  BEGIN
    INSERT INTO "Cutting_layout" ("Card_code", "PK_Material", "PK_Tile_format", "PK_Employee")
    VALUES ('КР-ТЕСТ', 1, 1, 1) RETURNING "PK_Cutting_layout", "PK_Document_status"
    INTO v_layout, v_status;
    IF v_status <> 1 THEN RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: новая карта должна быть черновиком'; END IF;
    RAISE NOTICE 'OK 10: новая карта получила статус «Черновик»';

    BEGIN
      INSERT INTO "Cutting_layout_position" ("Item_number", "Length", "Width", "Quantity", "PK_Cutting_layout", "PK_Detail")
      VALUES (1, 2400, 600, 1, v_layout, 5);
      RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: деталь другого материала принята';
    EXCEPTION WHEN SQLSTATE 'BR001' THEN RAISE NOTICE 'OK 11: деталь другого материала отклонена'; END;

    BEGIN
      INSERT INTO "Cutting_layout_position" ("Item_number", "Length", "Width", "Quantity", "PK_Cutting_layout")
      VALUES (1, 3000, 2000, 1, v_layout);
      RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: деталь больше листа принята';
    EXCEPTION WHEN SQLSTATE 'BR001' THEN RAISE NOTICE 'OK 12: деталь, не помещающаяся на лист, отклонена'; END;

    BEGIN   -- пустую карту утвердить нельзя
      UPDATE "Cutting_layout" SET "PK_Document_status" = 3 WHERE "PK_Cutting_layout" = v_layout;
      RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: пустая карта утверждена';
    EXCEPTION WHEN SQLSTATE 'BR001' THEN RAISE NOTICE 'OK 13: пустая карта не утверждается'; END;

    -- в черновике допустимы позиция без детали и размер, отличный от размера детали,
    -- но утвердить такую карту нельзя
    INSERT INTO "Cutting_layout_position" ("Item_number", "Length", "Width", "Quantity", "PK_Cutting_layout", "PK_Detail")
    VALUES (1, 700, 500, 4, v_layout, 1), (2, 100, 100, 1, v_layout, NULL);
    BEGIN
      UPDATE "Cutting_layout" SET "PK_Document_status" = 3 WHERE "PK_Cutting_layout" = v_layout;
      RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: карта с неверным размером и позицией без детали утверждена';
    EXCEPTION WHEN SQLSTATE 'BR001' THEN
      GET STACKED DIAGNOSTICS v_err = MESSAGE_TEXT;
      IF v_err NOT LIKE '%Не указана деталь%' OR v_err NOT LIKE '%не совпадает с размером%' THEN
        RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: в сообщении нет всех проблем: %', v_err;
      END IF;
      RAISE NOTICE 'OK 14: утверждение блокируется, проблемы перечислены одним сообщением';
    END;
    DELETE FROM "Cutting_layout_position" WHERE "PK_Cutting_layout" = v_layout;

    -- количество не совпадает с составом изделия (нужно 4)
    INSERT INTO "Cutting_layout_position" ("Item_number", "Length", "Width", "Quantity", "PK_Cutting_layout", "PK_Detail")
    VALUES (1, 750, 500, 1, v_layout, 1);
    BEGIN
      UPDATE "Cutting_layout" SET "PK_Document_status" = 3 WHERE "PK_Cutting_layout" = v_layout;
      RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: карта с неверным количеством утверждена';
    EXCEPTION WHEN SQLSTATE 'BR001' THEN RAISE NOTICE 'OK 15: неверное количество блокирует утверждение'; END;

    UPDATE "Cutting_layout_position" SET "Quantity" = 4 WHERE "PK_Cutting_layout" = v_layout;
    CALL pr_approve_cutting_layout(v_layout);
    SELECT "PK_Document_status" INTO v_status FROM "Cutting_layout" WHERE "PK_Cutting_layout" = v_layout;
    IF v_status <> 3 THEN RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: карта не утверждена'; END IF;
    RAISE NOTICE 'OK 16: корректная карта утверждена процедурой';

    SELECT count(*) INTO v_cnt FROM "Consumption_rate" cr
    WHERE cr."PK_Cutting_layout" = v_layout AND cr."PK_Document_status" = 3;
    IF v_cnt <> 1 THEN RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: норма листа не создана (%)', v_cnt; END IF;
    RAISE NOTICE 'OK 17: норма листа создана автоматически';

    -- правка позиции утверждённой карты возвращает карту и её нормы в черновик
    UPDATE "Cutting_layout_position" SET "Quantity" = 5 WHERE "PK_Cutting_layout" = v_layout;
    SELECT "PK_Document_status" INTO v_status FROM "Cutting_layout" WHERE "PK_Cutting_layout" = v_layout;
    SELECT count(*) INTO v_cnt FROM "Consumption_rate"
    WHERE "PK_Cutting_layout" = v_layout AND "PK_Document_status" = 1;
    IF v_status <> 1 OR v_cnt <> 1 THEN
      RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: карта/норма не вернулись в черновик (%, %)', v_status, v_cnt;
    END IF;
    RAISE NOTICE 'OK 18: правка утверждённой карты возвращает её и нормы в черновик';

    UPDATE "Cutting_layout_position" SET "Quantity" = 4 WHERE "PK_Cutting_layout" = v_layout;
    CALL pr_approve_cutting_layout(v_layout);
    SELECT count(*) INTO v_cnt FROM "Consumption_rate" WHERE "PK_Cutting_layout" = v_layout;
    SELECT "PK_Document_status" INTO v_status FROM "Cutting_layout" WHERE "PK_Cutting_layout" = v_layout;
    IF v_cnt <> 1 OR v_status <> 3 THEN
      RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: повторное утверждение дало % норм (статус карты %)', v_cnt, v_status;
    END IF;
    RAISE NOTICE 'OK 19: повторное утверждение не плодит дубли норм';

    -- новая утверждённая норма архивирует прежнюю
    INSERT INTO "Consumption_rate" ("Consumption_code", "Significance_of_the_norm", "PK_Material",
                                    "PK_Assembly_unit", "PK_Document_status")
    VALUES ('ТЕСТ-АРХ', 20, 5, 1, 3);
    SELECT "PK_Document_status" INTO v_status FROM "Consumption_rate" WHERE "PK_Consumption_rate" = 9;
    IF v_status <> 4 THEN RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: прежняя норма не заархивирована'; END IF;
    RAISE NOTICE 'OK 20: прежняя норма ушла в архив при утверждении новой';

    -- архивная норма: версию обновлять можно, значение — нет, в черновик вернуть можно
    UPDATE "Consumption_rate" SET "Version" = 'v9.0' WHERE "PK_Consumption_rate" = 9;
    BEGIN
      UPDATE "Consumption_rate" SET "Significance_of_the_norm" = 99 WHERE "PK_Consumption_rate" = 9;
      RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: значение архивной нормы изменено';
    EXCEPTION WHEN SQLSTATE 'BR001' THEN NULL; END;
    UPDATE "Consumption_rate" SET "PK_Document_status" = 1, "Significance_of_the_norm" = 18
    WHERE "PK_Consumption_rate" = 9;
    RAISE NOTICE 'OK 21: архивную норму можно только вернуть в черновик';

    RAISE EXCEPTION 'откат тестовых данных' USING ERRCODE = 'TS001';
  EXCEPTION WHEN SQLSTATE 'TS001' THEN
    RAISE NOTICE 'Тестовые данные откачены';
  END;

  -- ---------- 3. сценарии серверной части (откатываются) ----------
  BEGIN
    -- PUT /layouts/1: нормы карты и позиции удаляются, карта возвращается в черновик,
    -- позиции и нормы создаются заново, затем карта проходит согласование
    DELETE FROM "Consumption_rate"
    WHERE "PK_Cutting_layout" = 1 AND "PK_Cutting_layout_position" IS NOT NULL;
    DELETE FROM "Cutting_layout_position" WHERE "PK_Cutting_layout" = 1;
    UPDATE "Cutting_layout" SET "PK_Document_status" = 1, "Date_of_approval" = NULL
    WHERE "PK_Cutting_layout" = 1;
    INSERT INTO "Cutting_layout_position" ("Item_number", "Length", "Width", "Quantity", "Description", "PK_Cutting_layout", "PK_Detail") VALUES
      (1, 750, 500, 4, 'Боковина тумбы', 1, 1), (2, 500, 400, 6, 'Полка', 1, 2),
      (3, 1200, 600, 1, 'Столешница', 1, 3),    (4, 1000, 100, 2, 'Царга', 1, 4);
    INSERT INTO "Consumption_rate" ("Consumption_code", "Significance_of_the_norm", "Loss_coefficient", "Version", "Date",
                                    "PK_Document_status", "PK_Detail", "PK_Material", "PK_Cutting_layout_position", "PK_Cutting_layout", "PK_Employee")
    SELECT 'ПН-СЦ-' || p."Item_number", 0.25, 1.00, 'v1.0', CURRENT_DATE, 1, p."PK_Detail", 1,
           p."PK_Cutting_layout_position", p."PK_Cutting_layout", 1
    FROM "Cutting_layout_position" p WHERE p."PK_Cutting_layout" = 1;
    UPDATE "Cutting_layout" SET "PK_Document_status" = 2 WHERE "PK_Cutting_layout" = 1;
    UPDATE "Cutting_layout" SET "PK_Document_status" = 3 WHERE "PK_Cutting_layout" = 1;
    UPDATE "Consumption_rate" SET "PK_Document_status" = 3
    WHERE "PK_Cutting_layout" = 1 AND "PK_Cutting_layout_position" IS NOT NULL;
    SELECT count(*) INTO v_cnt FROM "Consumption_rate"
    WHERE "PK_Cutting_layout" = 1 AND "PK_Document_status" = 3;
    IF v_cnt <> 4 THEN RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: после правки карты утверждено норм: %', v_cnt; END IF;
    RAISE NOTICE 'OK 22: правка и повторное утверждение карты, как делает приложение';

    -- PUT /norms/9 и смена статусов нормы: 3 → 1 → 2 → 3
    UPDATE "Consumption_rate" SET "PK_Document_status" = 1, "Date" = CURRENT_DATE WHERE "PK_Consumption_rate" = 9;
    UPDATE "Consumption_rate" SET "PK_Document_status" = 2 WHERE "PK_Consumption_rate" = 9;
    UPDATE "Consumption_rate" SET "PK_Document_status" = 3 WHERE "PK_Consumption_rate" = 9;
    RAISE NOTICE 'OK 23: правка и согласование нормы, как делает приложение';

    -- консолидация: свежие нормы находятся по метке 'auto' и переводятся в черновик
    CALL pr_consolidate_norms(1);
    UPDATE "Consumption_rate" SET "PK_Document_status" = 1, "PK_Employee" = 2
    WHERE "PK_Finished_product" = 1 AND "PK_Detail" IS NULL AND "PK_Assembly_unit" IS NULL
      AND "Version" = 'auto';
    GET DIAGNOSTICS v_cnt = ROW_COUNT;
    IF v_cnt = 0 THEN RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: консолидация не создала нормы с меткой auto'; END IF;
    RAISE NOTICE 'OK 24: консолидация создала % норм, они переведены в черновик', v_cnt;

    -- повторная консолидация: версии прежних норм (в том числе архивных) обновляются
    UPDATE "Consumption_rate" SET "Version" = 'v1.0'
    WHERE "PK_Finished_product" = 1 AND "PK_Detail" IS NULL AND "PK_Assembly_unit" IS NULL;
    CALL pr_consolidate_norms(1);
    RAISE NOTICE 'OK 25: повторная консолидация проходит';

    RAISE EXCEPTION 'откат тестовых данных' USING ERRCODE = 'TS001';
  EXCEPTION WHEN SQLSTATE 'TS001' THEN
    RAISE NOTICE 'Тестовые данные откачены';
  END;

  -- ---------- 4. вспомогательные функции и расчёты ----------
  IF NOT (fn_check_inn('7707083893') AND NOT fn_check_inn('7707083894')
          AND fn_check_inn('500100732259') AND NOT fn_check_inn('50010073225A')) THEN
    RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: fn_check_inn';
  END IF;
  RAISE NOTICE 'OK 26: fn_check_inn работает для 10 и 12 цифр';

  IF fn_unit_multiplier(5) <> 1 OR fn_unit_multiplier(1) <> 2 THEN
    RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: fn_unit_multiplier';
  END IF;
  RAISE NOTICE 'OK 27: fn_unit_multiplier считает вхождения по дереву';

  SELECT fn_summary_total(1) INTO v_num;
  IF v_num <> 2766.86 THEN RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: себестоимость стола % вместо 2766.86', v_num; END IF;
  SELECT kim INTO v_num FROM fn_kim(1, 5032500);
  IF v_num <> 100.00 THEN RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: fn_kim'; END IF;
  SELECT "limit" INTO v_num FROM fn_limit_card(1, 5) WHERE name = 'ЛДСП 16 Белый';
  IF v_num <> 5 THEN RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: fn_limit_card'; END IF;
  IF (SELECT error FROM fn_layout_check(1, 1,
        '[{"PK_Detail":1,"Length":750,"Width":500,"Quantity":4}]'::jsonb)) IS NOT NULL
     OR (SELECT error FROM fn_layout_check(1, 1,
        '[{"Length":3000,"Width":2000,"Quantity":1}]'::jsonb)) IS NULL THEN
    RAISE EXCEPTION 'ТЕСТ ПРОВАЛЕН: fn_layout_check';
  END IF;
  RAISE NOTICE 'OK 28: расчётные функции (себестоимость, КИМ, лимит, проверка карты) дают ожидаемые значения';

  RAISE NOTICE 'Все автотесты пройдены';
END $$;
