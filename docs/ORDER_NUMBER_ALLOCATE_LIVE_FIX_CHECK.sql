-- Run in live Supabase SQL editor after applying
-- 20260922170000_fix_order_number_lpad_truncation.sql

-- 1) Confirm next number continues after 999 as 1000+ (not 14x)
SELECT public.allocate_order_number('TUC') AS next_should_be_1000_or_higher;

-- 2) Orders created after 999 that reused low serials (likely from lpad bug)
SELECT order_number, created_at, customer_id, is_deleted
FROM public.orders
WHERE order_number ~ '^TUC/26-27/[0-9]{3}$'
  AND (substring(order_number FROM '/([0-9]+)$'))::int BETWEEN 100 AND 200
  AND created_at > (
    SELECT created_at FROM public.orders WHERE order_number = 'TUC/26-27/999' LIMIT 1
  )
ORDER BY created_at;
