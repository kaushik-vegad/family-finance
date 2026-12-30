import { Navigate, Route, Routes } from 'react-router-dom'
import { AppLockGate } from './components/AppLockGate'
import { AppShell } from './components/AppShell'
import { AuthGate } from './components/AuthGate'
import { AuthProvider } from './contexts/AuthContext'
import { WorkspaceProvider } from './contexts/WorkspaceContext'
import { AccountsPage } from './pages/AccountsPage'
import { AnalyticsPage } from './pages/AnalyticsPage'
import { BudgetPage } from './pages/BudgetPage'
import { FirePlanningPage } from './pages/FirePlanningPage'
import { GoalsPage } from './pages/GoalsPage'
import { HomePage } from './pages/HomePage'
import { InvestmentsPage } from './pages/InvestmentsPage'
import { LoansPage } from './pages/LoansPage'
import { MembersPage } from './pages/MembersPage'
import { RecurringPage } from './pages/RecurringPage'
import { RemindersPage } from './pages/RemindersPage'
import { SettingsPage } from './pages/SettingsPage'
import { SpendPage } from './pages/SpendPage'
import { StatementImportPage } from './pages/StatementImportPage'

export default function App() {
  return (
    <AuthProvider>
      <AuthGate>
        <AppLockGate>
          <WorkspaceProvider>
            <AppShell>
              <Routes>
                <Route path="/" element={<HomePage />} />
                <Route path="/analytics" element={<AnalyticsPage />} />
                <Route path="/reminders" element={<RemindersPage />} />
                <Route path="/spend" element={<SpendPage />} />
                <Route path="/accounts" element={<AccountsPage />} />
                <Route path="/recurring" element={<RecurringPage />} />
                <Route path="/loans" element={<LoansPage />} />
                <Route path="/investments" element={<InvestmentsPage />} />
                <Route path="/import" element={<StatementImportPage />} />
                <Route path="/budget" element={<BudgetPage />} />
                <Route path="/goals" element={<GoalsPage />} />
                <Route path="/fire" element={<FirePlanningPage />} />
                <Route path="/members" element={<MembersPage />} />
                <Route path="/settings" element={<SettingsPage />} />
                <Route path="*" element={<Navigate to="/" replace />} />
              </Routes>
            </AppShell>
          </WorkspaceProvider>
        </AppLockGate>
      </AuthGate>
    </AuthProvider>
  )
}
