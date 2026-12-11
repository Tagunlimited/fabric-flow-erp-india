-- Fix: auth user vaishnavict@tuc.com exists but profiles row is missing.
-- That causes Employee Access UI error: "User exists but no profile found."
--
-- Run in live Supabase SQL Editor.

ALTER TABLE public.employees
  ADD COLUMN IF NOT EXISTS user_id uuid REFERENCES auth.users (id) ON DELETE SET NULL;

CREATE INDEX IF NOT EXISTS idx_employees_user_id ON public.employees (user_id)
  WHERE user_id IS NOT NULL;

DO $$
DECLARE
  v_user_id uuid := '4efb499d-2ace-47c9-81db-977dcd815d77';
  v_email text := 'vaishnavict@tuc.com';
  v_full_name text;
  v_phone text;
  v_department text;
  v_role text;
  v_profile_id uuid;
BEGIN
  -- Pull name from auth metadata / employee row
  SELECT COALESCE(
    NULLIF(trim(u.raw_user_meta_data->>'full_name'), ''),
    (SELECT e.full_name FROM public.employees e
     WHERE e.user_id = v_user_id OR lower(coalesce(e.personal_email, '')) = lower(v_email)
     LIMIT 1),
    'Vaishnavi C Thakkar'
  )
  INTO v_full_name
  FROM auth.users u
  WHERE u.id = v_user_id;

  IF v_full_name IS NULL THEN
    RAISE EXCEPTION 'Auth user % not found', v_user_id;
  END IF;

  SELECT
    COALESCE(NULLIF(trim(e.personal_phone), ''), NULLIF(trim(u.raw_user_meta_data->>'phone'), ''), NULL),
    COALESCE(NULLIF(trim(e.department), ''), NULLIF(trim(u.raw_user_meta_data->>'department'), ''), 'Sales'),
    COALESCE(NULLIF(trim(e.designation), ''), 'sales manager')
  INTO v_phone, v_department, v_role
  FROM auth.users u
  LEFT JOIN public.employees e
    ON e.user_id = u.id OR lower(coalesce(e.personal_email, '')) = lower(v_email)
  WHERE u.id = v_user_id
  LIMIT 1;

  -- Normalize role to values used by the app
  v_role := CASE lower(trim(coalesce(v_role, '')))
    WHEN 'admin' THEN 'admin'
    WHEN 'sales' THEN 'sales manager'
    WHEN 'sales manager' THEN 'sales manager'
    WHEN 'employee' THEN 'sales manager'
    ELSE 'sales manager'
  END;

  -- Profile by user_id?
  SELECT id INTO v_profile_id
  FROM public.profiles
  WHERE user_id = v_user_id
  LIMIT 1;

  -- Or by email?
  IF v_profile_id IS NULL THEN
    SELECT id INTO v_profile_id
    FROM public.profiles
    WHERE lower(email) = lower(v_email)
    LIMIT 1;
  END IF;

  IF v_profile_id IS NOT NULL THEN
    UPDATE public.profiles
    SET
      user_id = v_user_id,
      full_name = v_full_name,
      email = v_email,
      phone = COALESCE(NULLIF(trim(phone), ''), v_phone),
      department = COALESCE(NULLIF(trim(department), ''), v_department),
      role = COALESCE(NULLIF(trim(role::text), ''), v_role),
      status = 'approved',
      updated_at = now()
    WHERE id = v_profile_id;

    RAISE NOTICE 'Updated existing profile id=% for user %', v_profile_id, v_user_id;
  ELSE
    INSERT INTO public.profiles (
      user_id,
      full_name,
      email,
      role,
      phone,
      department,
      status
    ) VALUES (
      v_user_id,
      v_full_name,
      v_email,
      v_role,
      v_phone,
      v_department,
      'approved'
    )
    RETURNING id INTO v_profile_id;

    RAISE NOTICE 'Created profile id=% for user %', v_profile_id, v_user_id;
  END IF;

  -- Ensure employee.user_id is linked
  UPDATE public.employees
  SET user_id = v_user_id
  WHERE (user_id IS NULL OR user_id IS DISTINCT FROM v_user_id)
    AND (
      lower(coalesce(personal_email, '')) = lower(v_email)
      OR lower(full_name) = lower(v_full_name)
    );
END $$;

-- Verify (should return 1 row with matching user_id + profile)
SELECT
  u.id AS auth_user_id,
  u.email AS auth_email,
  p.id AS profile_id,
  p.full_name,
  p.role,
  p.status,
  e.id AS employee_id,
  e.employee_code,
  e.user_id AS employee_user_id
FROM auth.users u
LEFT JOIN public.profiles p ON p.user_id = u.id
LEFT JOIN public.employees e ON e.user_id = u.id OR lower(coalesce(e.personal_email, '')) = lower(u.email)
WHERE u.id = '4efb499d-2ace-47c9-81db-977dcd815d77';
