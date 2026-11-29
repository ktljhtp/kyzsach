import { Router } from 'express';
import { PoolClient } from 'pg';
import { audit, can } from '../auth';
import { one, q, tx } from '../db';
import { a, HttpError, int, need, round, str } from '../http';
import { checkTransition, STATUS_NAME } from '../transitions';
import { ensureLayoutBaseline, ensureNormBaseline, markRecalcDetail, snapshotLayout, snapshotNorm } from '../versions';

export const layoutsRouter = Router();

// Запрос 3: карта раскроя для материала и формата плиты — функция БД fn_layouts (КИМ считается в БД)
layoutsRouter.get(
  '/layouts',
  a(async (req, res) => {
    res.json(await q(`SELECT * FROM fn_layouts($1, $2, $3)`, [int(req.query.material), int(req.query.format), int(req.query.status)]));
  }),
);

layoutsRouter.get(
  '/layouts/:id',
  a(async (req, res) => {
    const head = await one(`SELECT * FROM v_layout_list WHERE "PK_Cutting_layout" = $1`, [req.params.id]);
    if (!head) throw new HttpError(404, 'Карта раскроя не найдена.');
    // norm — доля листа на 1 деталь по площади (как в v_detail_norm): сумма по карте = 1 лист
    const positions = await q(
      `SELECT p.*, d."Name" detail_name, d."Cipher" detail_cipher,
              (p."Length"::bigint * p."Width")::numeric / NULLIF(SUM(p."Length"::bigint * p."Width" * p."Quantity") OVER (), 0) AS norm
       FROM "Cutting_layout_position" p LEFT JOIN "Detail" d ON d."PK_Detail" = p."PK_Detail"
       WHERE p."PK_Cutting_layout" = $1 ORDER BY p."Item_number", p."PK_Cutting_layout_position"`,
      [req.params.id],
    );
    res.json({ ...head, positions });
  }),
);

interface LayoutBody {
  Card_code: string;
  PK_Material: number;
  PK_Tile_format: number;
  Description_of_the_diagram?: string;
  positions: { PK_Detail: number | null; Length: number; Width: number; Quantity: number; Description?: string }[];
}

function parseBody(b: any): LayoutBody {
  const positions = Array.isArray(b.positions) ? b.positions : [];
  if (!positions.length) throw new HttpError(400, 'Добавьте в карту хотя бы одну деталь.');
  return {
    Card_code: need(str(b.Card_code), 'Код карты'),
    PK_Material: need(int(b.PK_Material), 'Материал'),
    PK_Tile_format: need(int(b.PK_Tile_format), 'Формат плиты'),
    Description_of_the_diagram: str(b.Description_of_the_diagram) ?? undefined,
    positions: positions.map((p: any, i: number) => ({
      PK_Detail: int(p.PK_Detail),
      Length: need(int(p.Length), `Длина (поз. ${i + 1})`),
      Width: need(int(p.Width), `Ширина (поз. ${i + 1})`),
      Quantity: need(int(p.Quantity), `Количество (поз. ${i + 1})`),
      Description: str(p.Description) ?? undefined,
    })),
  };
}

async function writeLayout(c: PoolClient, id: number | null, b: LayoutBody, empId: number, action: string): Promise<number> {
  const chk = await one(`SELECT * FROM fn_layout_check($1, $2, $3::jsonb)`, [b.PK_Tile_format, b.PK_Material, JSON.stringify(b.positions)], c);
  if (!chk || chk.error) throw new HttpError(400, chk?.error ?? 'Карта раскроя не прошла проверку.');
  const parts: number = chk.parts;
  const kim: number = chk.kim_factor;
  const mat = (await one(`SELECT "Name" FROM "Material" WHERE "PK_Material" = $1`, [b.PK_Material], c))!;
  const sheetTotal: number = chk.used_area; // мм² всех деталей на плите

  if (id) {
    await ensureLayoutBaseline(c, id, empId);
    await q(`UPDATE "Cutting_layout" SET "PK_Document_status" = 1 WHERE "PK_Cutting_layout" = $1`, [id], c);
    // нормы, порождённые позициями этой карты, пересоздаются; прежние сохраняются в истории
    const old = await q<{ id: number }>(`SELECT "PK_Consumption_rate" id FROM "Consumption_rate" WHERE "PK_Cutting_layout" = $1 AND "PK_Cutting_layout_position" IS NOT NULL`, [id], c);
    for (const n of old) {
      await ensureNormBaseline(c, n.id, empId);
      await snapshotNorm(c, n.id, 'Удалена при изменении карты раскроя', empId);
    }
    const oldDetails = await q<{ d: number }>(`SELECT "PK_Detail" d FROM "Cutting_layout_position" WHERE "PK_Cutting_layout" = $1 AND "PK_Detail" IS NOT NULL`, [id], c);
    for (const o of oldDetails) await markRecalcDetail(c, o.d);
    await q(`DELETE FROM "Consumption_rate" WHERE "PK_Cutting_layout" = $1 AND "PK_Cutting_layout_position" IS NOT NULL`, [id], c);
    await q(`DELETE FROM "Cutting_layout_position" WHERE "PK_Cutting_layout" = $1`, [id], c);
    await q(
      `UPDATE "Cutting_layout" SET "Card_code"=$1,"Number_of_parts_from_a_single_sheet"=$2,"Material_utilization_factor"=$3,
         "Description_of_the_diagram"=$4,"PK_Document_status"=1,"PK_Material"=$5,"PK_Tile_format"=$6,"PK_Employee"=$7,"Date_of_approval"=NULL
       WHERE "PK_Cutting_layout"=$8`,
      [b.Card_code, parts, kim, b.Description_of_the_diagram ?? null, b.PK_Material, b.PK_Tile_format, empId, id], c,
    );
  } else {
    const r = await one(
      `INSERT INTO "Cutting_layout" ("Card_code","Number_of_parts_from_a_single_sheet","Material_utilization_factor",
         "Description_of_the_diagram","PK_Document_status","PK_Material","PK_Tile_format","PK_Employee")
       VALUES ($1,$2,$3,$4,1,$5,$6,$7) RETURNING "PK_Cutting_layout" id`,
      [b.Card_code, parts, kim, b.Description_of_the_diagram ?? null, b.PK_Material, b.PK_Tile_format, empId], c,
    );
    id = r!.id;
  }

  // позиции + автоматический расчёт подетальных норм: 1 / количество деталей из плиты
  for (const [i, p] of b.positions.entries()) {
    const pos = await one(
      `INSERT INTO "Cutting_layout_position" ("Item_number","Length","Width","Quantity","Description","PK_Cutting_layout","PK_Detail")
       VALUES ($1,$2,$3,$4,$5,$6,$7) RETURNING "PK_Cutting_layout_position" id`,
      [i + 1, p.Length, p.Width, p.Quantity, p.Description ?? null, id, p.PK_Detail], c,
    );
    if (p.PK_Detail) {
      const dn = await one(`SELECT "Name" FROM "Detail" WHERE "PK_Detail" = $1`, [p.PK_Detail], c);
      const nid = await one(
        `INSERT INTO "Consumption_rate" ("Consumption_code","Significance_of_the_norm","Loss_coefficient","Version","Date","Description",
           "PK_Document_status","PK_Detail","PK_Material","PK_Cutting_layout_position","PK_Cutting_layout","PK_Employee")
         VALUES ($1,$2,1.00,'v1.0',CURRENT_DATE,$3,1,$4,$5,$6,$7,$8) RETURNING "PK_Consumption_rate" id`,
        [`ПН-${b.Card_code}-${i + 1}`.slice(0, 20), round((p.Length * p.Width) / sheetTotal, 6), `Доля листа ${mat.Name} на «${dn?.Name}» по карте ${b.Card_code}`,
         p.PK_Detail, b.PK_Material, pos!.id, id, empId], c,
      );
      await snapshotNorm(c, nid!.id, 'Создана по карте раскроя', empId);
      await markRecalcDetail(c, p.PK_Detail);
    }
  }
  await snapshotLayout(c, id!, action, empId);
  return id!;
}

layoutsRouter.post(
  '/layouts',
  can('norm:edit'),
  a(async (req, res) => {
    const b = parseBody(req.body);
    const id = await tx((c) => writeLayout(c, null, b, req.user!.id, 'Создание'));
    await audit(req, 'Создание', 'Карта раскроя', b.Card_code);
    res.json({ id });
  }),
);

layoutsRouter.put(
  '/layouts/:id',
  can('norm:edit'),
  a(async (req, res) => {
    const b = parseBody(req.body);
    await tx((c) => writeLayout(c, Number(req.params.id), b, req.user!.id, 'Изменение'));
    await audit(req, 'Изменение', 'Карта раскроя', `${b.Card_code} (возврат в черновик)`);
    res.json({ ok: true });
  }),
);

layoutsRouter.delete(
  '/layouts/:id',
  can('norm:edit'),
  a(async (req, res) => {
    await tx(async (c) => {
      const ds = await q<{ d: number }>(`SELECT "PK_Detail" d FROM "Cutting_layout_position" WHERE "PK_Cutting_layout" = $1 AND "PK_Detail" IS NOT NULL`, [req.params.id], c);
      for (const d of ds) await markRecalcDetail(c, d.d);
      await q(`DELETE FROM "Consumption_rate" WHERE "PK_Cutting_layout" = $1`, [req.params.id], c);
      await q(`DELETE FROM "Cutting_layout" WHERE "PK_Cutting_layout" = $1`, [req.params.id], c);
    });
    await audit(req, 'Удаление', 'Карта раскроя', `#${req.params.id}`);
    res.json({ ok: true });
  }),
);

// смена статуса карты: статусы порождённых норм меняются вместе с ней
layoutsRouter.post(
  '/layouts/:id/status',
  can('norm:edit'),
  a(async (req, res) => {
    const id = Number(req.params.id);
    const to = need(int(req.body.to), 'Статус');
    await tx(async (c) => {
      const cur = await one(`SELECT "PK_Document_status" s, "Card_code" code FROM "Cutting_layout" WHERE "PK_Cutting_layout" = $1 FOR UPDATE`, [id], c);
      if (!cur) throw new HttpError(404, 'Карта раскроя не найдена.');
      checkTransition(req.user!, cur.s, to);
      if (to === 3) {
        const dup = await one(
          `SELECT cl."Card_code", d."Name" FROM "Cutting_layout_position" p
           JOIN "Cutting_layout" cl ON cl."PK_Cutting_layout" = p."PK_Cutting_layout" AND cl."PK_Document_status" = 3 AND cl."PK_Cutting_layout" <> $1
           JOIN "Detail" d ON d."PK_Detail" = p."PK_Detail"
           WHERE p."PK_Detail" IN (SELECT "PK_Detail" FROM "Cutting_layout_position" WHERE "PK_Cutting_layout" = $1 AND "PK_Detail" IS NOT NULL) LIMIT 1`,
          [id], c,
        );
        if (dup) throw new HttpError(409, `Деталь «${dup.Name}» уже раскроена в утверждённой карте ${dup.Card_code}. Переведите её в архив.`);
      }
      await ensureLayoutBaseline(c, id, req.user!.id);
      const norms = await q<{ id: number }>(`SELECT "PK_Consumption_rate" id FROM "Consumption_rate" WHERE "PK_Cutting_layout" = $1 AND "PK_Cutting_layout_position" IS NOT NULL`, [id], c);
      for (const n of norms) await ensureNormBaseline(c, n.id, req.user!.id);
      if (to === 3) {
        // проверка карты, статус порождённых норм и обновление норм листа — в БД
        await q(`CALL pr_approve_cutting_layout($1)`, [id], c);
      } else {
        await q(`UPDATE "Cutting_layout" SET "PK_Document_status"=$1 WHERE "PK_Cutting_layout"=$2`, [to, id], c);
        await q(`UPDATE "Consumption_rate" SET "PK_Document_status"=$1, "Date"=CURRENT_DATE WHERE "PK_Cutting_layout"=$2 AND "PK_Cutting_layout_position" IS NOT NULL`, [to, id], c);
      }
      for (const n of norms) await snapshotNorm(c, n.id, `Статус карты: ${STATUS_NAME[cur.s]} → ${STATUS_NAME[to]}`, req.user!.id);
      await snapshotLayout(c, id, `Статус: ${STATUS_NAME[cur.s]} → ${STATUS_NAME[to]}`, req.user!.id);
      const ds = await q<{ d: number }>(`SELECT "PK_Detail" d FROM "Cutting_layout_position" WHERE "PK_Cutting_layout" = $1 AND "PK_Detail" IS NOT NULL`, [id], c);
      for (const d of ds) await markRecalcDetail(c, d.d);
      await audit(req, 'Статус карты', cur.code, `${STATUS_NAME[cur.s]} → ${STATUS_NAME[to]}`);
    });
    res.json({ ok: true });
  }),
);

// возврат к предыдущей версии карты
layoutsRouter.post(
  '/layouts/:id/restore',
  can('norm:approve'),
  a(async (req, res) => {
    const id = Number(req.params.id);
    const v = await one(`SELECT * FROM "Norm_version" WHERE "PK_Norm_version" = $1 AND "Entity" = 'layout' AND "Entity_id" = $2`, [req.body.versionId, id]);
    if (!v) throw new HttpError(404, 'Версия не найдена.');
    const s = v.Snapshot;
    const b = parseBody({ ...s, positions: s.positions });
    await tx((c) => writeLayout(c, id, b, req.user!.id, `Восстановление версии ${v.Version_no}`));
    await audit(req, 'Восстановление', 'Карта раскроя', `${b.Card_code}: версия ${v.Version_no}`);
    res.json({ ok: true });
  }),
);
