-- Complejo Rehue · corrección 2
-- Supabase no permite UPDATE sin WHERE desde la app. Reemplaza dos funciones; no toca datos.
-- Pegar entero en SQL Editor y ejecutar una vez.

create or replace function rehue_instalar(p_nombre text, p_lotes int, p_alias text, p_admin_nombre text, p_admin_clave text,
                                          p_lote int, p_lote_nombre text, p_pin text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare t uuid; uid int;
begin
  lock table rehue_usuarios in exclusive mode;
  if exists (select 1 from rehue_usuarios) then raise exception 'La plataforma ya está instalada'; end if;
  if p_lotes is null or p_lotes < 2 or p_lotes > 60 then raise exception 'La cantidad de lotes tiene que estar entre 2 y 60'; end if;
  if p_lote is null or p_lote < 1 or p_lote > p_lotes then raise exception 'Tu número de lote no existe'; end if;
  if p_pin !~ '^[0-9]{4,8}$' then raise exception 'El PIN tiene que tener entre 4 y 8 números'; end if;
  if length(coalesce(p_admin_clave, '')) < 8 then raise exception 'La clave del administrador necesita al menos 8 caracteres'; end if;
  update rehue_cfg set nombre = left(p_nombre, 80), lotes = p_lotes, alias = left(coalesce(p_alias, ''), 80), admin_nombre = left(p_admin_nombre, 60) where id = 1;
  insert into rehue_usuarios (lote) select g from generate_series(1, p_lotes) g;
  update rehue_usuarios set nombre = left(coalesce(p_lote_nombre, ''), 60), soporte = true, pin_hash = crypt(p_pin, gen_salt('bf'))
   where lote = p_lote returning id into uid;
  insert into rehue_usuarios (nombre, es_admin, pin_hash) values (left(p_admin_nombre, 60), true, crypt(p_admin_clave, gen_salt('bf')));
  insert into rehue_log (quien, texto) values ('Soporte técnico (lote ' || p_lote || ')', 'Instaló la plataforma con ' || p_lotes || ' lotes');
  insert into rehue_sesiones (usuario) values (uid) returning token into t;
  return jsonb_build_object('token', t);
end $$;

create or replace function rehue_accion(p_token uuid, p_tipo text, p_d jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  u rehue_usuarios := _rehue_u(p_token);
  c rehue_cfg; pr rehue_props; cj rehue_cajas; pg rehue_pagos; ga rehue_gastos; ob rehue_usuarios;
  d jsonb := coalesce(p_d, '{}'::jsonb);
  gestor boolean; quien text; hoy date := _rehue_hoy();
  n int; si int; no int; tot numeric; cuo numeric; txt text; v_pin text; ar int;
begin
  select * into c from rehue_cfg;
  gestor := u.es_admin or u.soporte;
  quien := case when u.es_admin then c.admin_nombre || ' (administrador)' else 'Soporte técnico (lote ' || u.lote || ')' end;

  if p_tipo = 'votar' then
    if u.lote is null then raise exception 'Solo votan los lotes'; end if;
    if d ->> 'voto' not in ('si', 'no') then raise exception 'Voto inválido'; end if;
    select * into pr from rehue_props where id = (d ->> 'prop')::int;
    if pr.id is null or pr.estado <> 'votacion' or pr.cierra < hoy then raise exception 'La votación está cerrada'; end if;
    insert into rehue_votos (prop, lote, voto) values (pr.id, u.lote, d ->> 'voto')
    on conflict (prop, lote) do update set voto = excluded.voto;

  elsif p_tipo = 'anotar' then
    if u.lote is null then raise exception 'Solo se anotan los lotes'; end if;
    n := (d ->> 'tarea')::int;
    if exists (select 1 from rehue_vol where tarea = n and lote = u.lote) then delete from rehue_vol where tarea = n and lote = u.lote;
    else insert into rehue_vol (tarea, lote) values (n, u.lote); end if;

  elsif p_tipo = 'comentar' then
    txt := btrim(d ->> 'texto'); if coalesce(txt, '') = '' then raise exception 'Escribí un comentario'; end if;
    insert into rehue_coment (prop, usuario, texto) values ((d ->> 'prop')::int, u.id, left(txt, 2000));

  elsif p_tipo = 'tarea' then
    txt := btrim(d ->> 'texto'); if coalesce(txt, '') = '' then raise exception 'Escribí la tarea'; end if;
    insert into rehue_tareas (prop, texto) values ((d ->> 'prop')::int, left(txt, 200));

  elsif p_tipo = 'prop' then
    txt := btrim(d ->> 'titulo'); if coalesce(txt, '') = '' then raise exception 'Falta el título'; end if;
    ar := _rehue_arch(u, d);
    insert into rehue_props (titulo, descr, autor, costo, archivo)
    values (left(txt, 120), left(coalesce(d ->> 'desc', ''), 4000), u.id, greatest(coalesce((d ->> 'costo')::numeric, 0), 0), ar);

  elsif p_tipo = 'pres' then
    if coalesce((d ->> 'monto')::numeric, 0) <= 0 then raise exception 'Falta el monto'; end if;
    ar := _rehue_arch(u, d);
    insert into rehue_pres (prop, prov, monto, plazo, nota, archivo, usuario)
    values ((d ->> 'prop')::int, left(d ->> 'prov', 120), (d ->> 'monto')::numeric, left(d ->> 'plazo', 60), left(d ->> 'nota', 300), ar, u.id);

  elsif p_tipo = 'pagar' then
    if u.lote is null then raise exception 'Solo pagan los lotes'; end if;
    select * into cj from rehue_cajas where id = (d ->> 'caja')::int;
    if cj.id is null or cj.cerrada then raise exception 'Esa caja está cerrada'; end if;
    if exists (select 1 from rehue_pagos where caja = cj.id and lote = u.lote and estado <> 'rechazado') then
      raise exception 'Ya avisaste este pago'; end if;
    ar := _rehue_arch(u, d);
    insert into rehue_pagos (caja, lote, monto, archivo) values (cj.id, u.lote, cj.cuota, ar);

  elsif p_tipo = 'reclamo' then
    txt := btrim(d ->> 'titulo'); if coalesce(txt, '') = '' then raise exception 'Contá qué pasa'; end if;
    ar := _rehue_arch(u, d);
    insert into rehue_reclamos (titulo, detalle, usuario, archivo) values (left(txt, 120), left(d ->> 'detalle', 2000), u.id, ar);

  elsif p_tipo = 'leer' then
    if u.lote is not null then
      insert into rehue_leidos (aviso, lote) select id, u.lote from rehue_avisos on conflict do nothing; end if;

  elsif p_tipo = 'cambiar_pin' then
    if u.pin_hash <> crypt(coalesce(d ->> 'actual', ''), u.pin_hash) then raise exception 'El PIN actual no coincide'; end if;
    txt := d ->> 'pin';
    if u.lote is null and length(coalesce(txt, '')) < 8 then raise exception 'La clave necesita al menos 8 caracteres'; end if;
    if u.lote is not null and coalesce(txt, '') !~ '^[0-9]{4,8}$' then raise exception 'El PIN tiene que tener entre 4 y 8 números'; end if;
    update rehue_usuarios set pin_hash = crypt(txt, gen_salt('bf')) where id = u.id;
    delete from rehue_sesiones where usuario = u.id and token <> p_token;

  -- ----- administrador o soporte -----
  elsif p_tipo in ('cfg', 'lote', 'pin') then
    if not gestor then raise exception 'No tenés permiso para esto'; end if;
    if p_tipo = 'cfg' then
      n := coalesce((d ->> 'lotes')::int, c.lotes);
      if n < 2 or n > 60 then raise exception 'La cantidad de lotes tiene que estar entre 2 y 60'; end if;
      if n > c.lotes then
        insert into rehue_usuarios (lote) select g from generate_series(c.lotes + 1, n) g on conflict do nothing;
      elsif n < c.lotes then
        if exists (select 1 from rehue_usuarios where lote > n and (soporte or es_admin))
           or exists (select 1 from rehue_pagos where lote > n) or exists (select 1 from rehue_votos where lote > n) then
          raise exception 'No se puede achicar: hay lotes con actividad por encima de ese número'; end if;
        begin
          delete from rehue_vol where lote > n;
          delete from rehue_leidos where lote > n;
          delete from rehue_usuarios where lote > n;
        exception when foreign_key_violation then
          raise exception 'No se puede achicar: hay lotes con actividad por encima de ese número';
        end;
      end if;
      if n <> c.lotes then insert into rehue_log (quien, texto) values (quien, 'Cambió la cantidad de lotes de ' || c.lotes || ' a ' || n); end if;
      if coalesce(d ->> 'alias', c.alias) <> c.alias then
        insert into rehue_log (quien, texto) values (quien, 'Cambió el alias de pago de "' || c.alias || '" a "' || left(d ->> 'alias', 80) || '"'); end if;
      if coalesce(d ->> 'nombre', c.nombre) <> c.nombre or coalesce(d ->> 'admin', c.admin_nombre) <> c.admin_nombre then
        insert into rehue_log (quien, texto) values (quien, 'Editó los datos del complejo'); end if;
      update rehue_cfg set nombre = left(coalesce(nullif(btrim(d ->> 'nombre'), ''), nombre), 80),
        admin_nombre = left(coalesce(nullif(btrim(d ->> 'admin'), ''), admin_nombre), 60),
        alias = left(coalesce(d ->> 'alias', alias), 80), lotes = n where id = 1;
    elsif p_tipo = 'lote' then
      update rehue_usuarios set nombre = left(coalesce(d ->> 'nombre', ''), 60) where lote = (d ->> 'lote')::int;
      if not found then raise exception 'Ese lote no existe'; end if;
      insert into rehue_log (quien, texto) values (quien, 'Editó el dueño del lote ' || (d ->> 'lote'));
    else
      n := (d ->> 'lote')::int;
      if n = 0 then
        if not u.soporte then raise exception 'La clave del administrador solo la restablece el soporte'; end if;
        select * into ob from rehue_usuarios where es_admin and lote is null limit 1;
        v_pin := substr(replace(gen_random_uuid()::text, '-', ''), 1, 10);
        txt := 'Restableció la clave del administrador';
      else
        select * into ob from rehue_usuarios where lote = n;
        v_pin := lpad((floor(random() * 10000))::int::text, 4, '0');
        txt := 'Generó un PIN nuevo para el lote ' || n;
      end if;
      if ob.id is null then raise exception 'Ese lote no existe'; end if;
      update rehue_usuarios set pin_hash = crypt(v_pin, gen_salt('bf')), intentos = 0, bloqueado_hasta = null where id = ob.id;
      delete from rehue_sesiones where usuario = ob.id and token <> p_token;
      insert into rehue_log (quien, texto) values (quien, txt);
    end if;

  -- ----- solo administrador -----
  else
    if not u.es_admin then raise exception 'Esto solo lo puede hacer el administrador'; end if;
    if p_tipo in ('abrir_votacion', 'cerrar_votacion', 'crear_caja', 'a_obra', 'terminar', 'descartar') then
      select * into pr from rehue_props where id = (d ->> 'prop')::int;
      if pr.id is null then raise exception 'No se encontró la propuesta'; end if;
    end if;

    if p_tipo = 'abrir_votacion' then
      if pr.estado <> 'discusion' then raise exception 'Esa propuesta no está en discusión'; end if;
      n := least(greatest(coalesce((d ->> 'dias')::int, 7), 1), 60);
      update rehue_props set estado = 'votacion', cierra = hoy + n where id = pr.id;
      insert into rehue_log (quien, texto) values (quien, 'Abrió la votación de "' || pr.titulo || '" por ' || n || ' días');

    elsif p_tipo = 'cerrar_votacion' then
      if pr.estado <> 'votacion' then raise exception 'Esa propuesta no está en votación'; end if;
      select count(*) filter (where voto = 'si'), count(*) filter (where voto = 'no') into si, no from rehue_votos where prop = pr.id;
      update rehue_props set estado = case when si > no then 'aprobada' else 'descartada' end, cierra = least(cierra, hoy) where id = pr.id;
      txt := 'Votación cerrada: ' || si || ' a favor, ' || no || ' en contra. ' || case when si > no then 'Aprobada.' else 'No se aprueba.' end;
      insert into rehue_coment (prop, usuario, texto) values (pr.id, u.id, txt);
      insert into rehue_log (quien, texto) values (quien, 'Cerró la votación de "' || pr.titulo || '" (' || si || ' a ' || no || ')');

    elsif p_tipo = 'crear_caja' then
      if pr.estado <> 'aprobada' then raise exception 'La propuesta tiene que estar aprobada'; end if;
      tot := coalesce(nullif((d ->> 'total')::numeric, 0), pr.costo);
      if tot <= 0 then raise exception 'Falta el monto total a recaudar'; end if;
      cuo := ceil(tot / c.lotes);
      insert into rehue_cajas (nombre, cuota, meta, prop, vence)
      values (pr.titulo, cuo, cuo * c.lotes, pr.id, coalesce(nullif(d ->> 'vence', '')::date, hoy + 30));
      update rehue_props set estado = 'recaudacion', costo = tot where id = pr.id;
      insert into rehue_log (quien, texto) values (quien, 'Creó la caja de "' || pr.titulo || '": $ ' || cuo || ' por lote');

    elsif p_tipo = 'a_obra' then
      if pr.estado <> 'recaudacion' then raise exception 'Estado inválido'; end if;
      update rehue_props set estado = 'obra' where id = pr.id;
      insert into rehue_log (quien, texto) values (quien, 'Pasó a obra "' || pr.titulo || '"');

    elsif p_tipo = 'terminar' then
      if pr.estado <> 'obra' then raise exception 'Estado inválido'; end if;
      update rehue_props set estado = 'terminada' where id = pr.id;
      update rehue_cajas set cerrada = true where prop = pr.id;
      insert into rehue_log (quien, texto) values (quien, 'Marcó como terminada "' || pr.titulo || '" y cerró su caja');

    elsif p_tipo = 'descartar' then
      if pr.estado <> 'discusion' then raise exception 'Solo se descartan propuestas en discusión'; end if;
      update rehue_props set estado = 'descartada' where id = pr.id;
      insert into rehue_log (quien, texto) values (quien, 'Descartó la propuesta "' || pr.titulo || '"');

    elsif p_tipo = 'elegir' then
      select prop, monto into n, tot from rehue_pres where id = (d ->> 'pres')::int;
      if n is null then raise exception 'No se encontró el presupuesto'; end if;
      update rehue_pres set elegido = (id = (d ->> 'pres')::int) where prop = n;
      update rehue_props set costo = tot where id = n and estado in ('discusion', 'votacion', 'aprobada');

    elsif p_tipo in ('confirmar', 'rechazar') then
      select * into pg from rehue_pagos where id = (d ->> 'pago')::int;
      if pg.id is null or pg.estado <> 'verificar' then raise exception 'Ese pago ya fue resuelto'; end if;
      update rehue_pagos set estado = case when p_tipo = 'confirmar' then 'confirmado' else 'rechazado' end where id = pg.id;
      insert into rehue_log (quien, texto) values (quien, case when p_tipo = 'confirmar' then 'Confirmó' else 'Marcó como no recibido' end
        || ' el aporte del lote ' || pg.lote || ' ($ ' || pg.monto || ')');

    elsif p_tipo = 'gasto' then
      select * into cj from rehue_cajas where id = (d ->> 'caja')::int;
      if cj.id is null or cj.cerrada then raise exception 'Esa caja está cerrada'; end if;
      txt := btrim(d ->> 'concepto'); tot := (d ->> 'monto')::numeric;
      if coalesce(txt, '') = '' or coalesce(tot, 0) <= 0 then raise exception 'Faltan el concepto o el monto'; end if;
      ar := _rehue_arch(u, d);
      insert into rehue_gastos (caja, concepto, monto, archivo) values (cj.id, left(txt, 200), tot, ar);
      insert into rehue_log (quien, texto) values (quien, 'Registró el gasto "' || left(txt, 200) || '" ($ ' || tot || ') en ' || cj.nombre);

    elsif p_tipo = 'anular' then
      select * into ga from rehue_gastos where id = (d ->> 'gasto')::int;
      txt := btrim(d ->> 'motivo');
      if ga.id is null or ga.anulado then raise exception 'Ese gasto ya está anulado'; end if;
      if coalesce(txt, '') = '' then raise exception 'Falta el motivo'; end if;
      update rehue_gastos set anulado = true, motivo = left(txt, 300) where id = ga.id;
      insert into rehue_log (quien, texto) values (quien, 'Anuló el gasto "' || ga.concepto || '" ($ ' || ga.monto || '). Motivo: ' || left(txt, 300));

    elsif p_tipo = 'aviso' then
      if coalesce(btrim(d ->> 'titulo'), '') = '' or coalesce(btrim(d ->> 'cuerpo'), '') = '' then raise exception 'Faltan el título o el mensaje'; end if;
      insert into rehue_avisos (titulo, cuerpo) values (left(d ->> 'titulo', 120), left(d ->> 'cuerpo', 4000));

    elsif p_tipo = 'reclamo_sig' then
      update rehue_reclamos set estado = case estado when 'Abierto' then 'En curso' else 'Resuelto' end where id = (d ->> 'reclamo')::int;

    else
      raise exception 'Acción desconocida';
    end if;
  end if;

  select * into u from rehue_usuarios where id = u.id;
  return jsonb_build_object('estado', _rehue_estado(u), 'pin', v_pin);
end $$;

