CREATE OR REPLACE FUNCTION public.hub_alimentacao(p_chave text)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $fn$
DECLARE
  v_cat uuid := '4b1d83c0-f7d7-4166-8cef-d8cf37ab9dcc';
  v_uid uuid; v_hoje date; v_fecha int; v_mes date; v_ini date; v_fim date;
  v_extra numeric; v_auto numeric; v_comp numeric; v_teto numeric; v_gasto numeric; v_ate date;
BEGIN
  IF p_chave IS NULL OR encode(sha256(convert_to(p_chave, 'UTF8')), 'hex') <> '366647718c997ef97b6299f1324bc2285bc9af8b9332efb96406d161d8d3639e' THEN
    RAISE EXCEPTION 'nao autorizado' USING ERRCODE = '42501';
  END IF;
  SELECT c.user_id INTO STRICT v_uid FROM public.categories c WHERE c.id = v_cat;
  v_hoje := (now() AT TIME ZONE 'America/Sao_Paulo')::date;
  SELECT make_date(f.year, f.month + 1, 1), f.start_date, f.end_date INTO v_mes, v_ini, v_fim
    FROM public.financial_cycles f WHERE f.user_id = v_uid AND v_hoje BETWEEN f.start_date AND f.end_date
    ORDER BY f.start_date DESC LIMIT 1;
  IF v_mes IS NULL THEN
    v_fecha := coalesce((SELECT u.billing_close_day FROM public.user_settings u WHERE u.user_id = v_uid), 20);
    v_mes := date_trunc('month', v_hoje)::date;
    IF extract(day FROM v_hoje) > v_fecha THEN v_mes := (v_mes + interval '1 month')::date; END IF;
    v_ini := (v_mes - interval '1 month')::date + v_fecha;
    v_fim := v_mes + v_fecha - 1;
  END IF;
  SELECT sum(bi.planned_amount) INTO v_extra
    FROM public.budgets b JOIN public.budget_items bi ON bi.budget_id = b.id
    WHERE b.user_id = v_uid AND b.year = extract(year FROM v_mes)::int
      AND b.month = extract(month FROM v_mes)::int - 1 AND bi.category_id = v_cat;
  SELECT sum(x.valor), coalesce(sum(x.valor) FILTER (WHERE x.pendente), 0) INTO v_auto, v_comp
    FROM (
      SELECT coalesce(i.amount, r.amount) AS valor,
        (i.status IS DISTINCT FROM 'confirmed' AND NOT EXISTS (
          SELECT 1 FROM public.transactions t WHERE t.user_id = v_uid AND t.affects_budget
            AND (t.date AT TIME ZONE 'America/Sao_Paulo')::date BETWEEN v_ini AND v_fim
            AND (t.recurrence_id = r.id OR t.recurrence_instance_id = i.id))) AS pendente
      FROM public.recurrences r
      LEFT JOIN public.subcategories s ON s.id = r.subcategory_id
      LEFT JOIN LATERAL (SELECT ri.id, ri.status, ri.amount FROM public.recurrence_instances ri
        WHERE ri.user_id = v_uid AND ri.recurrence_id = r.id AND ri.year = extract(year FROM v_mes)::int
          AND ri.month = extract(month FROM v_mes)::int - 1 ORDER BY ri.created_at LIMIT 1) i ON true
      WHERE r.user_id = v_uid AND r.is_active AND r.type = 'despesa'
        AND coalesce(s.category_id, r.category_id) = v_cat
        AND r.start_date < (v_mes + interval '1 month')::date
        AND (r.end_date IS NULL OR r.end_date >= v_mes)
        AND (coalesce(r.total_installments, 0) = 0 OR
          (extract(year FROM v_mes)::int - extract(year FROM r.start_date)::int) * 12
          + extract(month FROM v_mes)::int - extract(month FROM r.start_date)::int + 1
          BETWEEN 1 AND r.total_installments)
        AND i.status IS DISTINCT FROM 'ignored'
    ) x;
  IF v_extra IS NOT NULL OR v_auto IS NOT NULL THEN
    v_teto := coalesce(v_extra, 0) + coalesce(v_auto, 0);
  END IF;
  SELECT coalesce(sum(t.amount), 0) INTO v_gasto
    FROM public.transactions t LEFT JOIN public.subcategories s ON s.id = t.subcategory_id
    WHERE t.user_id = v_uid AND t.type = 'despesa' AND t.affects_budget
      AND coalesce(t.status, 'confirmed') NOT IN ('ignored', 'to_classify')
      AND coalesce(s.category_id, t.category_id) = v_cat
      AND (t.date AT TIME ZONE 'America/Sao_Paulo')::date BETWEEN v_ini AND v_fim;
  SELECT max((t.created_at AT TIME ZONE 'America/Sao_Paulo')::date) INTO v_ate
    FROM public.transactions t WHERE t.user_id = v_uid;
  RETURN json_build_object('inicio', v_ini, 'fim', v_fim, 'teto', v_teto, 'gasto', v_gasto,
    'disponivel', v_teto - (v_gasto + v_comp), 'lancado_ate', v_ate);
END $fn$;
REVOKE ALL ON FUNCTION public.hub_alimentacao(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.hub_alimentacao(text) TO anon;