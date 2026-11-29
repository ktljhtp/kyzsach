import { Router } from 'express';
import { audit, can } from '../auth';
import { one, q, tx } from '../db';
import { a, HttpError, int, need, num } from '../http';
import { ensureNormBaseline, snapshotNorm } from '../versions';

export const calcRouter = Router();

/** Запрос 1: сводная норма на изделие с ценой и стоимостью — функция БД fn_summary_rows. */
export async function summaryRows(productId: number) {
  return q(`SELECT * FROM fn_summary_rows($1)`, [productId]);
}

calcRouter.get(
  '/calc/summary/:product',
  a(async (req, res) => {
    const pid = Number(req.params.product);
    const product = await one(`SELECT * FROM "Finished_product" WHERE "PK_Finished_product" = $1`, [pid]);
    if (!product) throw new HttpError(404, 'Изделие не найдено.');
    const rows = await summaryRows(pid);
    const stored = await q(
      `SELECT cr."PK_Consumption_rate" id, cr."PK_Material" pk_material, cr."Significance_of_the_norm" value, cr."Version" version,
              cr."Date" date, cr."PK_Document_status" status_id, ds."Name" status_name
       FROM "Consumption_rate" cr JOIN "Document_status" ds ON ds."PK_Document_status" = cr."PK_Document_status"
       WHERE cr."PK_Finished_product" = $1 AND cr."PK_Detail" IS NULL AND cr."PK_Assembly_unit" IS NULL
       ORDER BY (cr."PK_Document_status" = 4), cr."PK_Consumption_rate" DESC`,
      [pid],
    );
    const byMat = new Map<number, any>();
    for (const s of stored) if (!byMat.has(s.pk_material)) byMat.set(s.pk_material, s); // первая = самая актуальная
    const kim = await q(`SELECT * FROM fn_product_kim($1)`, [pid]);
    const total = (await one(`SELECT fn_summary_total($1) AS t`, [pid]))!.t;
    res.json({ product, rows: rows.map((r) => ({ ...r, stored: byMat.get(r.pk_material) ?? null })), kim, total });
  }),
);

// Консолидация: процедура БД pr_consolidate_norms + оформление результата как черновика на согласование
calcRouter.post(
  '/calc/consolidate/:product',
  can('norm:consolidate'),
  a(async (req, res) => {
    const pid = Number(req.params.product);
    const n = await tx(async (c) => {
      const old = await q<{ id: number }>(
        `SELECT "PK_Consumption_rate" id FROM "Consumption_rate" WHERE "PK_Finished_product" = $1 AND "PK_Detail" IS NULL AND "PK_Assembly_unit" IS NULL`,
        [pid], c,
      );
      for (const o of old) {
        await ensureNormBaseline(c, o.id, req.user!.id);
        await snapshotNorm(c, o.id, 'Заменена при консолидации', req.user!.id);
      }
      await q(`CALL pr_consolidate_norms($1)`, [pid], c);
      const fresh = await q<{ id: number }>(
        `UPDATE "Consumption_rate" SET "PK_Document_status" = 1, "PK_Employee" = $2
         WHERE "PK_Finished_product" = $1 AND "PK_Detail" IS NULL AND "PK_Assembly_unit" IS NULL AND "Version" = 'auto'
         RETURNING "PK_Consumption_rate" id`,
        [pid, req.user!.id], c,
      );
      for (const f of fresh) await snapshotNorm(c, f.id, 'Консолидация сводной нормы', req.user!.id);
      await q(`UPDATE "Assembly_unit" SET "Needs_recalc" = FALSE WHERE "PK_Finished_product" = $1`, [pid], c);
      await q(`UPDATE "Finished_product" SET "Needs_recalc" = FALSE WHERE "PK_Finished_product" = $1`, [pid], c);
      return fresh.length;
    });
    await audit(req, 'Консолидация', 'Изделие', `#${pid}: норм ${n}`);
    res.json({ count: n });
  }),
);

// Запрос 6: детали без подетальной нормы или карты раскроя
calcRouter.get(
  '/calc/completeness',
  a(async (req, res) => {
    res.json(await q(`SELECT * FROM fn_completeness($1)`, [int(req.query.product)]));
  }),
);

// контроль данных: детали, «тихо» выпавшие из расчёта (view v_norm_data_check)
calcRouter.get(
  '/calc/data-check',
  a(async (_req, res) => res.json(await q(`SELECT * FROM v_norm_data_check ORDER BY "Cipher"`))),
);

// Запрос 2: расчёт потребности на программу (процедура БД pr_calc_requirements)
calcRouter.post(
  '/calc/requirements/:program',
  can('requirements:calc'),
  a(async (req, res) => {
    const pid = Number(req.params.program);
    const p = await one(`SELECT 1 x FROM "Production_program" WHERE "PK_Production_program" = $1`, [pid]);
    if (!p) throw new HttpError(404, 'Программа не найдена.');
    await q(`CALL pr_calc_requirements($1)`, [pid]);
    await audit(req, 'Расчёт потребности', 'Программа', `#${pid}`);
    res.json({ ok: true });
  }),
);

// ---------- КИМ «на лету» по формату плиты и занятой площади (fn_kim) ----------
calcRouter.get(
  '/calc/kim',
  a(async (req, res) => {
    const r = await one(`SELECT * FROM fn_kim($1, $2)`, [need(int(req.query.format), 'Формат'), num(req.query.area) ?? 0]);
    if (!r) throw new HttpError(404, 'Формат не найден.');
    res.json(r);
  }),
);
