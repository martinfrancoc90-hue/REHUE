# Complejo Rehue · app del consorcio

App web para celular: propuestas de mejora, votación por lote, cajas de recaudación, libro de caja a la vista, comunicados, reclamos y registro de actividad.

## Archivos
- `index.html`: toda la app.
- `config.js`: URL y clave publishable de Supabase. Vacío = modo modelo con datos de ejemplo.
- `supabase.sql`: instalación completa de la base. Se ejecuta una sola vez en Supabase > SQL Editor.
- `manifest.webmanifest`, `icon-192.png`, `icon-512.png`: para instalarla en el celular.

## Puesta en marcha
1. Crear un proyecto en Supabase y ejecutar `supabase.sql` en el SQL Editor.
2. Copiar en `config.js` la Project URL y la clave publishable (Settings > API Keys).
3. Subir todos los archivos a un repositorio de GitHub y activar GitHub Pages (rama main, raíz).
4. Abrir la app: la primera vez pide la configuración inicial. Quien la completa queda como soporte técnico y define la clave inicial del administrador.
5. En Más > Lotes, dueños y PIN: generar el PIN de cada lote y enviarlo por WhatsApp.

## Roles
- Vecino (lote + PIN): propone, opina, vota, avisa pagos, se anota como voluntario, reclama.
- Administrador (clave): comunicados, votaciones, cajas, confirmar pagos, gastos, reclamos, datos y PIN.
- Soporte técnico (permiso extra sobre un lote): datos del complejo, lotes, PIN y clave del administrador. No opera plata ni votaciones.

## Seguridad
- Las tablas no son accesibles desde afuera; todo pasa por funciones `rehue_*` que validan la sesión.
- PIN guardado cifrado; 5 intentos fallidos bloquean 15 minutos.
- Pagos resueltos, gastos y registro de actividad no se pueden editar ni borrar (los gastos se anulan con motivo).
- La clave publishable de `config.js` es pública por diseño. Nunca subir la clave secreta (service_role).
