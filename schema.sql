create extension if not exists pg_cron; create extension if not exists pg_net;
create table accounts(id uuid primary key default gen_random_uuid(),
 user_id uuid not null default auth.uid() references auth.users on delete cascade,
 email text, uid text not null check(uid~'^\d{9,10}$'), nickname text not null,
 primogems int not null default 0 check(primogems>=0),
 adventure_rank int not null default 1 check(adventure_rank between 1 and 60),
 status text not null default 'NORMAL' check(status in('NORMAL','FARMING','PAUSED','CHECK_REQUIRED')),
 created_at timestamptz default now(), updated_at timestamptz default now(), unique(user_id,uid));
create table primogem_history(id bigint generated always as identity primary key,
 account_id uuid not null references accounts on delete cascade,
 previous_amount int, new_amount int, difference int, created_at timestamptz default now());
create table level_history(id bigint generated always as identity primary key,
 account_id uuid not null references accounts on delete cascade,
 previous_level int, new_level int, created_at timestamptz default now());
create table daily_commissions(id bigint generated always as identity primary key,
 account_id uuid not null references accounts on delete cascade, daily_date date not null,
 completed boolean not null default false, completed_at timestamptz,
 created_at timestamptz default now(), updated_at timestamptz default now(), unique(account_id,daily_date));
create table settings(user_id uuid primary key default auth.uid() references auth.users on delete cascade,
 discord_webhook text check(discord_webhook like 'https://discord.com/api/webhooks/%'));
create table notification_logs(id bigint generated always as identity primary key,
 user_id uuid not null references auth.users on delete cascade, notification_date date,
 notification_type text, message text, sent_at timestamptz default now(), status text,
 unique(user_id,notification_date,notification_type));

create function track() returns trigger language plpgsql security definer set search_path=public as $$
begin
 new.updated_at=now();
 if new.primogems<>old.primogems then insert into primogem_history(account_id,previous_amount,new_amount,difference)
  values(old.id,old.primogems,new.primogems,new.primogems-old.primogems); end if;
 if new.adventure_rank<>old.adventure_rank then insert into level_history(account_id,previous_level,new_level)
  values(old.id,old.adventure_rank,new.adventure_rank); end if;
 return new;
end$$;
create trigger t_track before update on accounts for each row execute function track();

alter table accounts enable row level security;
alter table settings enable row level security;
alter table notification_logs enable row level security;
alter table primogem_history enable row level security;
alter table level_history enable row level security;
alter table daily_commissions enable row level security;
create policy own on accounts for all to authenticated using(user_id=auth.uid()) with check(user_id=auth.uid());
create policy own on settings for all to authenticated using(user_id=auth.uid()) with check(user_id=auth.uid());
create policy own on notification_logs for select to authenticated using(user_id=auth.uid());
create policy own on primogem_history for select to authenticated using(account_id in(select id from accounts));
create policy own on level_history for select to authenticated using(account_id in(select id from accounts));
create policy own on daily_commissions for all to authenticated
 using(account_id in(select id from accounts)) with check(account_id in(select id from accounts));

-- วันของเกมเปลี่ยนตอน 03:00 เวลาไทย จึง "รีเซ็ต" เองและไม่ซ้ำ
-- ทดสอบเวลาจำลอง: select send_daily_reminders('2027-01-05');
create function send_daily_reminders(d date default ((now() at time zone 'Asia/Bangkok')-interval '3 hours')::date)
returns void language plpgsql security definer set search_path=public as $$
declare r record; msg text; n bigint;
begin
 for r in select a.user_id, s.discord_webhook hook, count(*) c, string_agg(a.nickname, E'\n' order by a.nickname) names
  from accounts a join settings s on s.user_id=a.user_id
  left join daily_commissions x on x.account_id=a.id and x.daily_date=d
  where a.status<>'PAUSED' and not coalesce(x.completed,false) and s.discord_webhook is not null
  group by 1,2
 loop
  msg := format(E'แจ้งเตือน Daily Commission\nยังมี %s บัญชีที่ไม่ได้ทำ\n\n%s', r.c, r.names);
  insert into notification_logs(user_id,notification_date,notification_type,message,status)
   values(r.user_id,d,'discord',msg,'queued') on conflict do nothing returning id into n;
  if n is not null then perform net.http_post(url:=r.hook, body:=jsonb_build_object('content',left(msg,1900))); end if;
 end loop;
end$$;
revoke execute on function send_daily_reminders(date) from public,anon,authenticated;
-- 16:00 UTC = 23:00 ไทย
select cron.schedule('genshin-reminder','0 16 * * *','select public.send_daily_reminders()');
