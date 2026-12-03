import { NextFunction, Request, RequestHandler, Response } from 'express';

export class HttpError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

export const a =
  (fn: (req: Request, res: Response, next: NextFunction) => Promise<any>): RequestHandler =>
  (req, res, next) => {
    fn(req, res, next).catch(next);
  };

export function errorHandler(err: any, _req: Request, res: Response, _next: NextFunction) {
  if (err instanceof HttpError) return res.status(err.status).json({ error: err.message });
  // ошибки разбора запроса (битый JSON, слишком большое тело) — это 4xx, а не сбой сервера
  if (err?.type === 'entity.parse.failed') return res.status(400).json({ error: 'Некорректный формат запроса (ожидается JSON).' });
  if (err?.type === 'entity.too.large') return res.status(413).json({ error: 'Слишком большой запрос.' });
  if (typeof err?.status === 'number' && err.status >= 400 && err.status < 500) return res.status(err.status).json({ error: 'Некорректный запрос.' });
  // Ошибки PostgreSQL → понятные сообщения
  // BR001 — нарушение бизнес-правила в триггере/функции БД, P0001 — RAISE EXCEPTION из процедур
  if (err?.code === 'BR001' || err?.code === 'P0001') return res.status(400).json({ error: String(err.message).trim() });
  switch (err?.code) {
    case '23503':
      return res.status(409).json({
        error: /delete/i.test(err.message) || /still referenced/i.test(err.detail ?? '')
          ? 'Запись используется в других данных — удалить её нельзя.'
          : 'Указана несуществующая связанная запись.',
      });
    case '23505':
      return res.status(409).json({ error: 'Такая запись уже существует.' });
    case '23514':
      return res.status(400).json({ error: 'Значение не прошло проверку.' });
    case '22P02':
    case '22003':
      return res.status(400).json({ error: err.message?.includes('партии') ? err.message : 'Число вне допустимого диапазона.' });
    case '22007':
    case '22008':
    case '2201W':
    case '2201X':
      return res.status(400).json({ error: 'Некорректное значение в одном из полей.' });
    case '22021':
    case '22P05':
      return res.status(400).json({ error: 'Текст содержит недопустимые символы.' });
    case '22001':
      return res.status(400).json({ error: 'Слишком длинное значение в одном из полей.' });
  }
  console.error(err);
  res.status(500).json({ error: 'Внутренняя ошибка сервера.' });
}

export const num = (v: any): number | null => {
  if (v === '' || v === null || v === undefined) return null;
  const n = Number(v);
  return Number.isFinite(n) ? n : null;
};
export const int = (v: any): number | null => {
  const n = num(v);
  return n === null ? null : Math.trunc(n);
};
export const str = (v: any): string | null => {
  if (v === null || v === undefined) return null;
  const s = String(v).trim();
  return s === '' ? null : s;
};
export const need = <T>(v: T | null | undefined, field: string): T => {
  if (v === null || v === undefined) throw new HttpError(400, `Заполните поле «${field}».`);
  return v;
};
/** Коэффициент потерь — множитель: 1,00 = без потерь, 1,05 = потери 5%. Допустимо от 1 до 2. */
export const lossCoef = (v: any, required = false): number => {
  const n = num(v);
  if (n === null && v !== null && v !== undefined && v !== '') throw new HttpError(400, 'Коэффициент потерь должен быть числом от 1,00 до 2,00.');
  if (n === null) {
    if (required) throw new HttpError(400, 'Заполните поле «Коэффициент потерь».');
    return 1;
  }
  if (n < 1 || n > 2) throw new HttpError(400, 'Коэффициент потерь — от 1,00 до 2,00 (например, 1,05 = потери 5%).');
  return n;
};
export const round = (v: number, d = 4) => {
  const k = 10 ** d;
  return Math.round((v + Number.EPSILON) * k) / k;
};
