// Roda o sincronizador de pedidos da Sanco (api/escala-sync.ts) numa VM, sem depender da Vercel.
// A VM tem IP fixo, que é o que a Escalasoft libera. Agendado a cada 5 minutos (cron):
//   npx tsx scripts/vm-sync/run.ts
//
// Variáveis de ambiente (ficam num arquivo só da VM, com permissão restrita; nunca no código):
//   ESCALA_SYNC_SECRET, ESCALA_USUARIO, ESCALA_SENHA, VITE_SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY
//   ESCALA_API_URL (opcional)
import type { VercelRequest, VercelResponse } from '@vercel/node'
import handler from '../../api/escala-sync'

const segredo = process.env.ESCALA_SYNC_SECRET ?? ''
if (!segredo) {
  console.error('ESCALA_SYNC_SECRET ausente nas variáveis de ambiente.')
  process.exit(2)
}

let status = 200
let corpo: unknown = null

// Imita só o que o handler usa de res: status(), json(), setHeader() e headersSent.
const res = {
  headersSent: false,
  setHeader() {},
  status(codigo: number) {
    status = codigo
    return res
  },
  json(valor: unknown) {
    corpo = valor
    res.headersSent = true
    return res
  },
}

const req = { method: 'POST', headers: { 'x-sync-secret': segredo }, query: {} }

await handler(req as unknown as VercelRequest, res as unknown as VercelResponse)

console.log(new Date().toISOString(), `HTTP ${status}`, JSON.stringify(corpo))
process.exit(status === 200 ? 0 : 1)
