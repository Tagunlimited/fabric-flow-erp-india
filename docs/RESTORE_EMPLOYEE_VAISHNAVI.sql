-- Restore employee "Vaishnavi C Thakkar" from surviving auth.users (+ profiles).
-- Auth user id: 4efb499d-2ace-47c9-81db-977dcd815d77
-- Email: vaishnavict@tuc.com
--
-- Live may not have employees.user_id yet — this script adds it first.
-- HR fields (address, DOB, bank, ID proof) were hard-deleted; placeholders are used.
-- Edit those afterward in People → Employees.
--
-- Run in Supabase SQL Editor (live).

-- 0) Ensure link column exists (safe if already present)
ALTER TABLE public.employees
  ADD COLUMN IF NOT EXISTS user_id uuid REFERENCES auth.users (id) ON DELETE SET NULL;

CREATE INDEX IF NOT EXISTS idx_employees_user_id ON public.employees (user_id)
  WHERE user_id IS NOT NULL;

DO $$
DECLARE
  v_user_id uuid := '4efb499d-2ace-47c9-81db-977dcd815d77';
  v_auth auth.users%ROWTYPE;
  v_profile public.profiles%ROWTYPE;
  v_full_name text;
  v_email text;
  v_phone text;
  v_department text;
  v_employee_code text;
  v_next_n integer;
  v_employee_id uuid;
  v_existing_id uuid;
  v_has_updated_at boolean;
BEGIN
  SELECT * INTO v_auth
  FROM auth.users
  WHERE id = v_user_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Auth user % not found', v_user_id;
  END IF;

  SELECT * INTO v_profile
  FROM public.profiles
  WHERE user_id = v_user_id
  LIMIT 1;

  v_full_name := COALESCE(
    NULLIF(trim(v_auth.raw_user_meta_data->>'full_name'), ''),
    NULLIF(trim(v_profile.full_name), ''),
    'Vaishnavi C Thakkar'
  );
  v_email := COALESCE(NULLIF(trim(v_auth.email), ''), NULLIF(trim(v_profile.email), ''), 'vaishnavict@tuc.com');
  v_phone := COALESCE(NULLIF(trim(v_profile.phone), ''), '0000000000');
  v_department := COALESCE(NULLIF(trim(v_profile.department), ''), 'Sales');

  -- Already restored? (by user_id / email / name)
  SELECT e.id INTO v_existing_id
  FROM public.employees e
  WHERE e.user_id = v_user_id
     OR lower(coalesce(e.personal_email, '')) = lower(v_email)
     OR lower(e.full_name) = lower(v_full_name)
  LIMIT 1;

  IF v_existing_id IS NOT NULL THEN
    UPDATE public.employees
    SET
      user_id = v_user_id,
      full_name = v_full_name,
      personal_email = v_email,
      personal_phone = CASE
        WHEN personal_phone IS NULL OR personal_phone IN ('', '0000000000') THEN v_phone
        ELSE personal_phone
      END,
      department = CASE
        WHEN department IS NULL OR trim(department) = '' THEN v_department
        ELSE department
      END
    WHERE id = v_existing_id;

    RAISE NOTICE 'Employee already existed — linked/updated id=%', v_existing_id;
  ELSE
    -- Next EMP#### code
    SELECT COALESCE(
      MAX(
        CASE
          WHEN employee_code ~ '^EMP[0-9]+$'
            THEN (substring(employee_code FROM 'EMP([0-9]+)'))::integer
          ELSE NULL
        END
      ),
      0
    ) + 1
    INTO v_next_n
    FROM public.employees;

    v_employee_code := 'EMP' || lpad(v_next_n::text, 4, '0');

    INSERT INTO public.employees (
      employee_code,
      full_name,
      personal_email,
      personal_phone,
      user_id,
      department,
      designation,
      employment_type,
      joining_date,
      date_of_birth,
      gender,
      address_line1,
      city,
      state,
      pincode,
      emergency_contact_name,
      emergency_contact_phone,
      avatar_url
    ) VALUES (
      v_employee_code,
      v_full_name,
      v_email,
      v_phone,
      v_user_id,
      v_department,
      COALESCE(NULLIF(trim(v_profile.role::text), ''), 'Sales Manager'),
      'Full-time',
      COALESCE(v_auth.created_at::date, CURRENT_DATE),
      DATE '1990-01-01',                 -- placeholder — update in UI
      'Female',                          -- placeholder — update in UI
      'To be updated',                   -- placeholder
      'To be updated',
      'Gujarat',
      '000000',
      'To be updated',
      v_phone,
      NULLIF(trim(v_auth.raw_user_meta_data->>'avatar_url'), '')
    )
    RETURNING id INTO v_employee_id;

    RAISE NOTICE 'Restored employee id=% code=% name=% email=%',
      v_employee_id, v_employee_code, v_full_name, v_email;
  END IF;

  -- Keep profile name/email in sync (sidebar permissions on auth user stay intact)
  UPDATE public.profiles
  SET
    full_name = v_full_name,
    email = v_email,
    phone = COALESCE(NULLIF(trim(phone), ''), v_phone),
    department = COALESCE(NULLIF(trim(department), ''), v_department),
    updated_at = now()
  WHERE user_id = v_user_id;
END $$;

-- Verify
SELECT
  e.id,
  e.employee_code,
  e.full_name,
  e.personal_email,
  e.personal_phone,
  e.department,
  e.designation,
  e.user_id,
  e.joining_date,
  p.role AS profile_role,
  p.status AS profile_status
FROM public.employees e
LEFT JOIN public.profiles p ON p.user_id = e.user_id
WHERE e.user_id = '4efb499d-2ace-47c9-81db-977dcd815d77'
   OR e.personal_email ILIKE '%vaishnavi%'
   OR e.full_name ILIKE '%vaishnavi%';
