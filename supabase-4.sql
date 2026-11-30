-- Complejo Rehue · ampliación 4: celular por lote para enviar el PIN por WhatsApp
-- Incluye también la ampliación 3 (lotes sin vender): si no la ejecutaste, alcanza con este archivo.
-- No borra datos. Pegar entero en SQL Editor y ejecutar una vez.

alter table rehue_usuarios add column if not exists activo boolean not null default true;
alter table rehue_usuarios add column if not exists celular text;
alter table rehue_cajas add column if not exists lotes int[];

create or replace function _rehue_estado(u rehue_usuarios) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare c rehue_cfg;
begin
  select * into c from rehue_cfg;
  return jsonb_build_object(
    'cfg', jsonb_build_object('nombre', c.nombre, 'admin', c.admin_nombre, 'alias', c.alias, 'lotes', c.lotes),
    'yo', jsonb_build_object('lote', u.lote, 'admin', u.es_admin, 'soporte', u.soporte, 'nombre', u.nombre),
    'lotes', coalesce((select jsonb_agg(jsonb_build_object('lote', lote, 'nombre', nombre, 'pin', pin_hash is not null, 'activo', activo,
                         'cel', case when u.es_admin or u.soporte then celular end) order by lote)
                       from rehue_usuarios where lote is not null), '[]'),
    'adminPin', exists (select 1 from rehue_usuarios where es_admin and pin_hash is not null),
    'props', coalesce((select jsonb_agg(jsonb_build_object(
        'id', p.id, 'titulo', p.titulo, 'desc', p.descr, 'autor', coalesce(us.lote, 0), 'costo', p.costo,
        'estado', p.estado, 'fecha', _rehue_f(p.creado), 'cierra', to_char(p.cierra, 'DD/MM/YY'),
        'abierta', p.estado = 'votacion' and p.cierra >= _rehue_hoy(), 'arch', p.archivo,
        'votos', coalesce((select jsonb_object_agg(v.lote::text, v.voto) from rehue_votos v where v.prop = p.id), '{}'),
        'com', coalesce((select jsonb_agg(jsonb_build_object('q', coalesce(cu.lote, 0), 't', co.texto, 'f', _rehue_f(co.creado)) order by co.id)
                         from rehue_coment co left join rehue_usuarios cu on cu.id = co.usuario where co.prop = p.id), '[]'),
        'pres', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'prov', x.prov, 'monto', x.monto, 'plazo', x.plazo, 'nota', x.nota, 'elegido', x.elegido, 'arch', x.archivo) order by x.id)
                          from rehue_pres x where x.prop = p.id), '[]'),
        'tareas', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 't', t.texto,
                              'q', coalesce((select jsonb_agg(vl.lote order by vl.lote) from rehue_vol vl where vl.tarea = t.id), '[]')) order by t.id)
                            from rehue_tareas t where t.prop = p.id), '[]')
      ) order by p.id desc) from rehue_props p left join rehue_usuarios us on us.id = p.autor), '[]'),
    'cajas', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nombre', nombre, 'cuota', cuota, 'meta', meta, 'prop', prop,
                         'vence', to_char(vence, 'DD/MM/YY'), 'cerrada', cerrada, 'lotes', to_jsonb(lotes)) order by id desc) from rehue_cajas), '[]'),
    'pagos', coalesce((select jsonb_agg(jsonb_build_object('id', g.id, 'caja', g.caja, 'lote', g.lote, 'monto', g.monto, 'estado', g.estado,
                         'fecha', _rehue_f(g.creado), 'arch', g.archivo, 'comp', a.nombre) order by g.id)
                       from rehue_pagos g left join rehue_archivos a on a.id = g.archivo), '[]'),
    'gastos', coalesce((select jsonb_agg(jsonb_build_object('id', g.id, 'caja', g.caja, 'concepto', g.concepto, 'monto', g.monto,
                          'fecha', _rehue_f(g.creado), 'arch', g.archivo, 'comp', a.nombre, 'anulado', g.anulado, 'motivo', g.motivo) order by g.id)
                        from rehue_gastos g left join rehue_archivos a on a.id = g.archivo), '[]'),
    'avisos', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 't', a.titulo, 'c', a.cuerpo, 'f', _rehue_f(a.creado),
                          'leidos', coalesce((select jsonb_agg(l.lote) from rehue_leidos l where l.aviso = a.id), '[]')) order by a.id desc)
                        from rehue_avisos a), '[]'),
    'reclamos', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 't', r.titulo, 'd', r.detalle, 'q', coalesce(us.lote, 0),
                            'f', _rehue_f(r.creado), 'estado', r.estado, 'arch', r.archivo) order by r.id desc)
                          from rehue_reclamos r left join rehue_usuarios us on us.id = r.usuario), '[]'),
    'log', coalesce((select jsonb_agg(jsonb_build_object('qn', x.quien, 't', x.texto, 'f', _rehue_f(x.creado)) order by x.id desc)
                     from (select * from rehue_log order by id desc limit 300) x), '[]')
  );
end $$;

create or replace function rehue_accion(p_token uuid, p_tipo text, p_d jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  u rehue_usuarios := _rehue_u(p_token);
  c rehue_cfg; pr rehue_props; cj rehue_cajas; pg rehue_pagos; ga rehue_gastos; ob rehue_usuarios;
  d jsonb := coalesce(p_d, '{}'::jsonb);
  gestor boolean; quien text; hoy date := _rehue_hoy();
  n int; si int; no int; tot numeric; cuo numeric; txt text; v_pin text; ar int; act int;
begin
  select * into c from rehue_cfg;
  select count(*) into act from rehue_usuarios where lote is not null and activo;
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
    if cj.lotes is not null and not (u.lote = any (cj.lotes)) then raise exception 'Tu lote no participa de esta caja'; end if;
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
  elsif p_tipo in ('cfg', 'lote', 'lote_activo', 'pin') then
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
      update rehue_usuarios set nombre = left(coalesce(d ->> 'nombre', ''), 60),
        celular = case when d ? 'celular' then nullif(left(regexp_replace(coalesce(d ->> 'celular', ''), '[^0-9]', '', 'g'), 20), '') else celular end
       where lote = (d ->> 'lote')::int;
      if not found then raise exception 'Ese lote no existe'; end if;
      insert into rehue_log (quien, texto) values (quien, 'Editó el dueño del lote ' || (d ->> 'lote'));
    elsif p_tipo = 'lote_activo' then
      select * into ob from rehue_usuarios where lote = (d ->> 'lote')::int;
      if ob.id is null then raise exception 'Ese lote no existe'; end if;
      if coalesce((d ->> 'activo')::boolean, true) then
        update rehue_usuarios set activo = true where id = ob.id;
        insert into rehue_log (quien, texto) values (quien, 'Activó el lote ' || ob.lote);
      else
        if ob.soporte then raise exception 'Ese lote es el del soporte técnico'; end if;
        if act <= 1 then raise exception 'Tiene que quedar al menos un lote activo'; end if;
        update rehue_usuarios set activo = false, pin_hash = null where id = ob.id;
        delete from rehue_sesiones where usuario = ob.id;
        insert into rehue_log (quien, texto) values (quien, 'Marcó el lote ' || ob.lote || ' como sin vender');
      end if;
    else
      n := (d ->> 'lote')::int;
      if n = 0 then
        if not u.soporte then raise exception 'La clave del administrador solo la restablece el soporte'; end if;
        select * into ob from rehue_usuarios where es_admin and lote is null limit 1;
        v_pin := substr(replace(gen_random_uuid()::text, '-', ''), 1, 10);
        txt := 'Restableció la clave del administrador';
      else
        select * into ob from rehue_usuarios where lote = n;
        if ob.id is not null and not ob.activo then raise exception 'Ese lote está marcado como sin vender. Activalo primero.'; end if;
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
      cuo := ceil(tot / act);
      insert into rehue_cajas (nombre, cuota, meta, prop, vence, lotes)
      values (pr.titulo, cuo, cuo * act, pr.id, coalesce(nullif(d ->> 'vence', '')::date, hoy + 30),
              array(select lote from rehue_usuarios where lote is not null and activo order by lote));
      update rehue_props set estado = 'recaudacion', costo = tot where id = pr.id;
      insert into rehue_log (quien, texto) values (quien, 'Creó la caja de "' || pr.titulo || '": $ ' || cuo || ' por lote, ' || act || ' lotes');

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

revoke all on function _rehue_estado(rehue_usuarios) from public, anon, authenticated;
