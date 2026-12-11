-- Fix order numbers past 999: PostgreSQL lpad('1000', 3, '0') TRUNCATES to '100',
-- so after TUC/26-27/999 the allocator reused low numbers (e.g. 142, 145, 146).
-- Format: keep 3-digit zero-pad below 1000; use full digits from 1000 upward.

CREATE OR REPLACE FUNCTION public.format_order_number_seq(p_seq integer)
RETURNS text
LANGUAGE sql
IMMUTABLE
AS $$
  SELECT CASE
    WHEN p_seq < 1000 THEN lpad(p_seq::text, 3, '0')
    ELSE p_seq::text
  END;
$$;

CREATE OR REPLACE FUNCTION public.allocate_order_number(p_prefix text)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_prefix text;
  v_fy text;
  v_seq integer;
  v_max_existing integer;
  v_candidate text;
  v_attempts integer := 0;
BEGIN
  v_prefix := upper(trim(coalesce(p_prefix, '')));
  IF v_prefix NOT IN ('TUC', 'RMO') THEN
    RAISE EXCEPTION 'p_prefix must be TUC or RMO';
  END IF;

  IF EXTRACT(MONTH FROM CURRENT_DATE) < 4 THEN
    v_fy :=
      to_char(date_trunc('year', CURRENT_DATE) - interval '1 year', 'YY')
      || '-'
      || to_char(date_trunc('year', CURRENT_DATE), 'YY');
  ELSE
    v_fy :=
      to_char(date_trunc('year', CURRENT_DATE), 'YY')
      || '-'
      || to_char(date_trunc('year', CURRENT_DATE) + interval '1 year', 'YY');
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtext('allocate_order_number:' || v_prefix || ':' || v_fy)
  );

  -- Numeric max of trailing serial (999 > 146), so we continue at 1000+ after the lpad bug.
  SELECT COALESCE(MAX((substring(o.order_number FROM '/([0-9]+)$'))::integer), 0)
  INTO v_max_existing
  FROM public.orders o
  WHERE o.order_number LIKE (v_prefix || '/' || v_fy || '/%');

  INSERT INTO public.order_number_counters (prefix, fy, last_seq)
  VALUES (v_prefix, v_fy, v_max_existing)
  ON CONFLICT (prefix, fy) DO UPDATE
    SET last_seq = GREATEST(public.order_number_counters.last_seq, EXCLUDED.last_seq);

  -- If counter was inflated by the lpad bug (e.g. 1420 while true max is 999),
  -- snap back down to the real max so the next number is max+1 (1000), not 1421.
  UPDATE public.order_number_counters
  SET last_seq = v_max_existing
  WHERE prefix = v_prefix
    AND fy = v_fy
    AND last_seq > v_max_existing
    AND last_seq >= 1000
    AND v_max_existing < 1000;

  LOOP
    v_attempts := v_attempts + 1;
    IF v_attempts > 10000 THEN
      RAISE EXCEPTION 'allocate_order_number: could not find free number for %/%', v_prefix, v_fy;
    END IF;

    UPDATE public.order_number_counters
    SET last_seq = last_seq + 1
    WHERE prefix = v_prefix AND fy = v_fy
    RETURNING last_seq INTO v_seq;

    v_candidate := v_prefix || '/' || v_fy || '/' || public.format_order_number_seq(v_seq);

    EXIT WHEN NOT EXISTS (
      SELECT 1 FROM public.orders o WHERE o.order_number = v_candidate
    );
  END LOOP;

  RETURN v_candidate;
END;
$$;

GRANT EXECUTE ON FUNCTION public.format_order_number_seq(integer) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.allocate_order_number(text) TO authenticated, service_role;

-- Keep legacy generate_order_number (if still present) consistent.
CREATE OR REPLACE FUNCTION public.generate_order_number()
RETURNS text
LANGUAGE plpgsql
AS $$
DECLARE
  next_num integer;
  fy_str text;
BEGIN
  IF EXTRACT(MONTH FROM CURRENT_DATE) < 4 THEN
    fy_str :=
      to_char(date_trunc('year', CURRENT_DATE) - interval '1 year', 'YY')
      || '-'
      || to_char(date_trunc('year', CURRENT_DATE), 'YY');
  ELSE
    fy_str :=
      to_char(date_trunc('year', CURRENT_DATE), 'YY')
      || '-'
      || to_char(date_trunc('year', CURRENT_DATE) + interval '1 year', 'YY');
  END IF;

  SELECT COALESCE(MAX((substring(order_number FROM '/([0-9]+)$'))::integer), 0) + 1
  INTO next_num
  FROM public.orders
  WHERE order_number LIKE 'TUC/' || fy_str || '/%';

  RETURN 'TUC/' || fy_str || '/' || public.format_order_number_seq(next_num);
END;
$$;

-- Resync counters now from true numeric max.
INSERT INTO public.order_number_counters (prefix, fy, last_seq)
SELECT
  upper(substring(o.order_number FROM '^(TUC|RMO)')) AS prefix,
  substring(o.order_number FROM '^(?:TUC|RMO)/([0-9]{2}-[0-9]{2})/') AS fy,
  max((substring(o.order_number FROM '/([0-9]+)$'))::integer) AS last_seq
FROM public.orders o
WHERE o.order_number ~ '^(TUC|RMO)/[0-9]{2}-[0-9]{2}(/[A-Z]{3})?/[0-9]+$'
GROUP BY 1, 2
ON CONFLICT (prefix, fy) DO UPDATE
  SET last_seq = GREATEST(public.order_number_counters.last_seq, EXCLUDED.last_seq);

-- Snap inflated counters (from lpad bug loop) back to real max when max is still < 1000.
UPDATE public.order_number_counters c
SET last_seq = m.real_max
FROM (
  SELECT
    upper(substring(o.order_number FROM '^(TUC|RMO)')) AS prefix,
    substring(o.order_number FROM '^(?:TUC|RMO)/([0-9]{2}-[0-9]{2})/') AS fy,
    max((substring(o.order_number FROM '/([0-9]+)$'))::integer) AS real_max
  FROM public.orders o
  WHERE o.order_number ~ '^(TUC|RMO)/[0-9]{2}-[0-9]{2}(/[A-Z]{3})?/[0-9]+$'
  GROUP BY 1, 2
) m
WHERE c.prefix = m.prefix
  AND c.fy = m.fy
  AND c.last_seq > m.real_max
  AND m.real_max < 1000
  AND c.last_seq >= 1000;

NOTIFY pgrst, 'reload schema';
