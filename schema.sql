begin;
create schema tag_private;
revoke all on schema tag_private from public, anon, authenticated;
grant usage on schema tag_private to authenticated;

create table tag_private.members(
 email text primary key check(email=lower(btrim(email))),
 full_name text not null check(length(full_name) between 1 and 120),
 role text not null check(role in ('admin','operator','viewer')),
 enabled boolean not null default true
);
create table tag_private.lines(
 line_key text primary key,
 linha text not null check(length(linha) between 1 and 500),
 comprimento numeric check(comprimento>=0),
 avanco numeric check(avanco>=0),
 check(line_key=upper(btrim(linha)) and linha !~* '(tie|extravasor)')
);
create table tag_private.prints(
 id uuid primary key, line_key text not null references tag_private.lines(line_key),
 actor_id uuid not null, responsavel text not null, ts timestamptz not null default now(),
 codes text[] not null default '{}', quantity int not null check(quantity>0 and quantity<=100000),
 obs text not null default '' check(length(obs)<=300),
 cancelled_at timestamptz, cancelled_by uuid, cancelled_reason text,
 check(cardinality(codes)=0 or cardinality(codes)=quantity)
);
create index prints_line_active on tag_private.prints(line_key) where cancelled_at is null;
create table tag_private.meta(singleton boolean primary key default true check(singleton),source text not null,excluded int not null check(excluded>=0));
insert into tag_private.meta values(true,'Base inicial',0);
alter table tag_private.members enable row level security;
alter table tag_private.lines enable row level security;
alter table tag_private.prints enable row level security;
alter table tag_private.meta enable row level security;
revoke all on all tables in schema tag_private from public,anon,authenticated;

create function tag_private.actor() returns tag_private.members
language sql security definer stable set search_path='' as $$
 select m.* from tag_private.members m join auth.users u on lower(u.email)=m.email
 where u.id=auth.uid() and u.email_confirmed_at is not null and m.enabled
$$;
revoke all on function tag_private.actor() from public,anon,authenticated;

create function tag_private.profile() returns jsonb language plpgsql security definer stable set search_path='' as $$
declare a tag_private.members; begin
 a:=tag_private.actor(); if a.email is null then raise exception 'Acesso não autorizado.' using errcode='42501'; end if;
 return jsonb_build_object('name',a.full_name,'role',a.role,'email',a.email,'id',auth.uid());
end $$;

create function tag_private.snapshot() returns jsonb language plpgsql security definer stable set search_path='' as $$
declare a tag_private.members; result jsonb; begin
 a:=tag_private.actor(); if a.email is null then raise exception 'Acesso não autorizado.' using errcode='42501'; end if;
 select jsonb_build_object('rows',coalesce((select jsonb_agg(jsonb_build_object('linha',l.linha,'comprimento',l.comprimento,'avanco',l.avanco) order by l.linha) from tag_private.lines l),'[]'::jsonb),
 'records',coalesce((select jsonb_agg(jsonb_build_object('id',p.id,'linha',l.linha,'responsavel',p.responsavel,'ts',floor(extract(epoch from p.ts)*1000),'codes',p.codes,'quantity',p.quantity,'obs',p.obs,'actor_id',p.actor_id,'cancelled',case when p.cancelled_at is not null then jsonb_build_object('ts',floor(extract(epoch from p.cancelled_at)*1000),'reason',p.cancelled_reason) else null end) order by p.ts) from tag_private.prints p join tag_private.lines l using(line_key)),'[]'::jsonb),
 'source',m.source,'excluded',m.excluded) into result from tag_private.meta m where m.singleton;
 return result;
end $$;

create function tag_private.register_print(p_id uuid,p_line text,p_codes text[],p_quantity int,p_obs text) returns uuid
language plpgsql security definer set search_path='' as $$
declare a tag_private.members; l tag_private.lines; planned numeric; printed bigint; normalized text[]; c text; existing tag_private.prints;
begin
 a:=tag_private.actor(); if a.email is null or a.role not in ('admin','operator') then raise exception 'Sem permissão para registrar.' using errcode='42501'; end if;
 if p_id is null or p_quantity is null or p_quantity not between 1 and 100000 or p_codes is null or cardinality(p_codes)>100000 or length(coalesce(p_obs,''))>300 then raise exception 'Registro inválido.'; end if;
 select * into l from tag_private.lines where line_key=upper(btrim(p_line)) for update;
 if not found then raise exception 'Linha não cadastrada.'; end if;
 select * into existing from tag_private.prints where id=p_id;
 if found then
   if existing.actor_id=auth.uid() and existing.line_key=l.line_key and existing.quantity=p_quantity and existing.codes=p_codes then return p_id; end if;
   raise exception 'Identificador já utilizado.';
 end if;
 if cardinality(p_codes)<>0 and cardinality(p_codes)<>p_quantity then raise exception 'Quantidade incompatível com os códigos.'; end if;
 select coalesce(array_agg(upper(btrim(v))),'{}'::text[]) into normalized from unnest(p_codes) v;
 if exists(select 1 from unnest(normalized) v where v is null or v='' or length(v)>200) or (select count(distinct v) from unnest(normalized) v)<>cardinality(normalized) then raise exception 'Códigos inválidos ou duplicados.'; end if;
 if exists(select 1 from tag_private.prints p,unnest(p.codes) v where p.line_key=l.line_key and p.cancelled_at is null and upper(btrim(v))=any(normalized)) then raise exception 'TAG já registrada nesta linha.'; end if;
 if l.comprimento>0 then
   planned:=greatest(1,round(l.comprimento/6)); select coalesce(sum(quantity),0) into printed from tag_private.prints where line_key=l.line_key and cancelled_at is null;
   if printed+p_quantity>planned then raise exception 'Quantidade superior ao saldo previsto da linha.'; end if;
 end if;
 insert into tag_private.prints(id,line_key,actor_id,responsavel,codes,quantity,obs) values(p_id,l.line_key,auth.uid(),a.full_name,p_codes,p_quantity,coalesce(p_obs,''));
 return p_id;
end $$;

create function tag_private.cancel_print(p_id uuid,p_reason text) returns boolean
language plpgsql security definer set search_path='' as $$
declare a tag_private.members; p tag_private.prints; begin
 a:=tag_private.actor(); if a.email is null or a.role not in ('admin','operator') then raise exception 'Sem permissão.' using errcode='42501'; end if;
 if p_reason is null or length(btrim(p_reason)) not between 1 and 300 then raise exception 'Informe motivo válido.'; end if;
 select * into p from tag_private.prints where id=p_id;
 if not found then raise exception 'Registro inexistente.'; end if;
 if a.role<>'admin' and p.actor_id<>auth.uid() then raise exception 'Somente o responsável ou administrador pode cancelar.' using errcode='42501'; end if;
 perform 1 from tag_private.lines where line_key=p.line_key for update;
 update tag_private.prints set cancelled_at=now(),cancelled_by=auth.uid(),cancelled_reason=btrim(p_reason) where id=p_id and cancelled_at is null;
 return found;
end $$;

create function tag_private.import_lines(p_rows jsonb,p_source text,p_excluded int) returns integer
language plpgsql security definer set search_path='' as $$
declare a tag_private.members; n int; begin
 a:=tag_private.actor(); if a.email is null or a.role<>'admin' then raise exception 'Somente administradores importam a base.' using errcode='42501'; end if;
 if jsonb_typeof(p_rows)<>'array' or jsonb_array_length(p_rows) not between 1 and 20000 or p_excluded is null or p_excluded<0 or length(coalesce(p_source,''))>300 then raise exception 'Arquivo inválido.'; end if;
 insert into tag_private.lines(line_key,linha,comprimento,avanco)
 select distinct on (upper(btrim(x.linha))) upper(btrim(x.linha)), btrim(x.linha),x.comprimento,x.avanco from jsonb_to_recordset(p_rows) x(linha text,comprimento numeric,avanco numeric)
 where x.linha is not null and btrim(x.linha)<>'' and x.linha !~* '(tie|extravasor)' order by upper(btrim(x.linha))
 on conflict(line_key) do update set linha=excluded.linha,comprimento=excluded.comprimento,avanco=excluded.avanco;
 get diagnostics n=row_count;
 update tag_private.meta set source=coalesce(p_source,'Atualização'),excluded=p_excluded where singleton;
 return n;
end $$;

create function tag_private.list_members() returns jsonb language plpgsql security definer stable set search_path='' as $$
declare a tag_private.members; begin a:=tag_private.actor(); if a.email is null or a.role<>'admin' then raise exception 'Sem permissão.' using errcode='42501'; end if;
 return coalesce((select jsonb_agg(to_jsonb(m) order by m.full_name) from tag_private.members m),'[]'::jsonb);
end $$;
create function tag_private.set_member(p_email text,p_name text,p_role text,p_enabled boolean) returns boolean language plpgsql security definer set search_path='' as $$
declare a tag_private.members; e text:=lower(btrim(p_email)); begin
 a:=tag_private.actor(); if a.email is null or a.role<>'admin' then raise exception 'Sem permissão.' using errcode='42501'; end if;
 if e is null or length(e)>254 or e !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' or p_name is null or length(btrim(p_name)) not between 1 and 120 or p_role is null or p_role not in ('admin','operator','viewer') or p_enabled is null then raise exception 'Usuário inválido.'; end if;
 if e=a.email and (p_role<>'admin' or not p_enabled) then raise exception 'Não é permitido remover sua própria administração.'; end if;
 insert into tag_private.members(email,full_name,role,enabled) values(e,btrim(p_name),p_role,p_enabled)
 on conflict(email) do update set full_name=excluded.full_name,role=excluded.role,enabled=excluded.enabled; return true;
end $$;

revoke all on all functions in schema tag_private from public,anon,authenticated;
grant execute on function tag_private.profile(),tag_private.snapshot(),tag_private.register_print(uuid,text,text[],int,text),tag_private.cancel_print(uuid,text),tag_private.import_lines(jsonb,text,int),tag_private.list_members(),tag_private.set_member(text,text,text,boolean) to authenticated;

create function public.tag_profile() returns jsonb language sql security invoker stable set search_path='' as $$select tag_private.profile()$$;
create function public.tag_snapshot() returns jsonb language sql security invoker stable set search_path='' as $$select tag_private.snapshot()$$;
create function public.tag_register(p_id uuid,p_line text,p_codes text[],p_quantity int,p_obs text) returns uuid language sql security invoker set search_path='' as $$select tag_private.register_print(p_id,p_line,p_codes,p_quantity,p_obs)$$;
create function public.tag_cancel(p_id uuid,p_reason text) returns boolean language sql security invoker set search_path='' as $$select tag_private.cancel_print(p_id,p_reason)$$;
create function public.tag_import(p_rows jsonb,p_source text,p_excluded int) returns integer language sql security invoker set search_path='' as $$select tag_private.import_lines(p_rows,p_source,p_excluded)$$;
create function public.tag_members() returns jsonb language sql security invoker stable set search_path='' as $$select tag_private.list_members()$$;
create function public.tag_member_set(p_email text,p_name text,p_role text,p_enabled boolean) returns boolean language sql security invoker set search_path='' as $$select tag_private.set_member(p_email,p_name,p_role,p_enabled)$$;

revoke all on function public.tag_profile(),public.tag_snapshot(),public.tag_register(uuid,text,text[],int,text),public.tag_cancel(uuid,text),public.tag_import(jsonb,text,int),public.tag_members(),public.tag_member_set(text,text,text,boolean) from public,anon,authenticated;
grant execute on function public.tag_profile(),public.tag_snapshot(),public.tag_register(uuid,text,text[],int,text),public.tag_cancel(uuid,text),public.tag_import(jsonb,text,int),public.tag_members(),public.tag_member_set(text,text,text,boolean) to authenticated;
commit;
