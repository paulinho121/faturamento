import { Navigate, Route, Routes } from 'react-router-dom'
import { Analytics } from '@vercel/analytics/react'
import { UpdatePrompt } from './ui/UpdatePrompt'
import { AuthProvider, useAuth } from './auth/AuthContext'
import { RequireRole } from './auth/RequireRole'
import { ToastProvider } from './ui/ToastContext'
import { LoginPage } from './routes/LoginPage'
import { SairPage } from './routes/SairPage'
import { SetPasswordPage } from './routes/SetPasswordPage'
import { DashboardPage } from './routes/diretor/DashboardPage'
import { DiretorPedidosPage } from './routes/diretor/PedidosPage'
import { OrientacoesPage } from './routes/diretor/OrientacoesPage'
import { BiPage } from './routes/diretor/BiPage'
import { ProdutosPage } from './routes/diretor/ProdutosPage'
import { UploadPage } from './routes/faturista/UploadPage'
import { FaturistaPedidosPage } from './routes/faturista/PedidosPage'
import { OrcamentosPage } from './routes/faturista/OrcamentosPage'
import { VendedorPage } from './routes/vendedor/VendedorPage'
import { VendedorPedidosPage } from './routes/vendedor/PedidosPage'
import { LogisticaPage } from './routes/logistica/LogisticaPage'
import { EntregasPage } from './routes/logistica/EntregasPage'
import { ClientePage } from './routes/cliente/ClientePage'
import { FinanceiroPage } from './routes/financeiro/FinanceiroPage'
import { FinanceiroPedidosPage } from './routes/financeiro/PedidosPage'
import { ConciliacaoPage } from './routes/financeiro/ConciliacaoPage'
import { DemosPage } from './routes/financeiro/DemosPage'
import { CertificadoPage } from './routes/diretor/CertificadoPage'
import { NotasEntradaPage } from './routes/diretor/NotasEntradaPage'
import { ImpostometroPage } from './routes/diretor/ImpostometroPage'
import { ApuracaoIrpjPage } from './routes/diretor/ApuracaoIrpjPage'
import { ContabilidadePage } from './routes/contabilidade/ContabilidadePage'
import { NotasServicoPage } from './routes/diretor/NotasServicoPage'
import { DevolucoesPage } from './routes/DevolucoesPage'
import { roleHome } from './lib/roleHome'
import { TvPage } from './routes/tv/TvPage'
import { TvAcessoPage } from './routes/tv/TvAcessoPage'

function RootRedirect() {
  const { session, profile, loading } = useAuth()
  if (loading) return null
  if (!session) return <Navigate to="/login" replace />
  if (!profile) return <Navigate to="/login" replace />
  return <Navigate to={roleHome(profile.role)} replace />
}

export default function App() {
  return (
    <AuthProvider>
      <ToastProvider>
        <Routes>
          <Route path="/" element={<RootRedirect />} />
          <Route path="/login" element={<LoginPage />} />
          <Route path="/sair" element={<SairPage />} />
          <Route path="/definir-senha" element={<SetPasswordPage />} />
          <Route
            path="/dashboard"
            element={
              <RequireRole role="diretor">
                <DashboardPage />
              </RequireRole>
            }
          />
          <Route
            path="/dashboard/pedidos"
            element={
              <RequireRole role="diretor">
                <DiretorPedidosPage />
              </RequireRole>
            }
          />
          <Route
            path="/dashboard/orientacoes"
            element={
              <RequireRole role="diretor">
                <OrientacoesPage />
              </RequireRole>
            }
          />
          <Route
            path="/contabilidade"
            element={
              <RequireRole role="contabilidade">
                <ContabilidadePage />
              </RequireRole>
            }
          />
          <Route
            path="/dashboard/impostometro"
            element={
              <RequireRole role={['diretor', 'contabilidade']}>
                <ImpostometroPage />
              </RequireRole>
            }
          />
          <Route
            path="/dashboard/apuracao-irpj"
            element={
              <RequireRole role={['diretor', 'contabilidade']}>
                <ApuracaoIrpjPage />
              </RequireRole>
            }
          />
          <Route
            path="/dashboard/notas-entrada"
            element={
              <RequireRole role={['diretor', 'contabilidade']}>
                <NotasEntradaPage />
              </RequireRole>
            }
          />
          <Route
            path="/devolucoes"
            element={
              <RequireRole role={['faturista', 'financeiro', 'diretor', 'contabilidade']}>
                <DevolucoesPage />
              </RequireRole>
            }
          />
          <Route
            path="/dashboard/nfse"
            element={
              <RequireRole role={['diretor', 'contabilidade']}>
                <NotasServicoPage />
              </RequireRole>
            }
          />
          <Route
            path="/dashboard/certificado"
            element={
              <RequireRole role={['diretor', 'contabilidade']}>
                <CertificadoPage />
              </RequireRole>
            }
          />
          <Route
            path="/dashboard/bi"
            element={
              <RequireRole role="diretor">
                <BiPage />
              </RequireRole>
            }
          />
          <Route
            path="/dashboard/produtos"
            element={
              <RequireRole role="diretor">
                <ProdutosPage />
              </RequireRole>
            }
          />
          <Route
            path="/operacoes"
            element={
              <RequireRole role="faturista">
                <UploadPage />
              </RequireRole>
            }
          />
          <Route
            path="/operacoes/pedidos"
            element={
              <RequireRole role="faturista">
                <FaturistaPedidosPage />
              </RequireRole>
            }
          />
          <Route
            path="/operacoes/orcamentos"
            element={
              <RequireRole role="faturista">
                <OrcamentosPage />
              </RequireRole>
            }
          />
          <Route
            path="/vendedor"
            element={
              <RequireRole role="vendedor">
                <VendedorPage />
              </RequireRole>
            }
          />
          <Route
            path="/vendedor/pedidos"
            element={
              <RequireRole role="vendedor">
                <VendedorPedidosPage />
              </RequireRole>
            }
          />
          <Route
            path="/logistica"
            element={
              <RequireRole role="logistica">
                <LogisticaPage />
              </RequireRole>
            }
          />
          <Route
            path="/logistica/entregas"
            element={
              <RequireRole role={['logistica', 'diretor']}>
                <EntregasPage />
              </RequireRole>
            }
          />
          <Route
            path="/cliente"
            element={
              <RequireRole role="cliente">
                <ClientePage />
              </RequireRole>
            }
          />
          <Route
            path="/financeiro"
            element={
              <RequireRole role="financeiro">
                <FinanceiroPage />
              </RequireRole>
            }
          />
          <Route
            path="/financeiro/conciliacao"
            element={
              <RequireRole role="financeiro">
                <ConciliacaoPage />
              </RequireRole>
            }
          />
          <Route
            path="/financeiro/pedidos"
            element={
              <RequireRole role="financeiro">
                <FinanceiroPedidosPage />
              </RequireRole>
            }
          />
          <Route
            path="/financeiro/demos"
            element={
              <RequireRole role="financeiro">
                <DemosPage />
              </RequireRole>
            }
          />
          <Route
            path="/tv"
            element={
              <RequireRole role={['financeiro', 'diretor', 'tv']}>
                <TvPage />
              </RequireRole>
            }
          />
          <Route path="/tv/acesso" element={<TvAcessoPage />} />
          <Route path="*" element={<Navigate to="/" replace />} />
        </Routes>
      </ToastProvider>
      <Analytics />
      <UpdatePrompt />
    </AuthProvider>
  )
}
