import { useQueryClient } from '@tanstack/react-query'
import {
  AlertCircle,
  ArrowUpRight,
  CheckCircle2,
  Flag,
  Loader2,
  Plus,
  TrendingUp,
  X,
} from 'lucide-react'
import { useMemo, useState } from 'react'
import {
  AddInvestmentDrawer,
  InvestmentDetailDrawer,
  type HoldingItem,
} from '../components/InvestmentDrawers'
import { useWorkspace, workspaceQueryKeys } from '../contexts/WorkspaceContext'
import { formatIsoDate, todayIstIso } from '../lib/dateUtils'
import {
  accruedValueMinor,
  assetTypeLabel,
  combinePortfolioStats,
  computeHoldingStats,
  describeInvestmentError,
  latestValuations,
  percentLabel,
  upcomingSipPayments,
  useWorkspaceInvestments,
  type Valuation,
} from '../lib/investmentRules'
import { formatMoney } from '../lib/moneyFormat'
import { useWorkspaceAccounts } from '../lib/workspaceData'

function money0(minor: number, currency: string): string {
  return formatMoney(minor, currency, { decimalDigits: 0 })
}

export function InvestmentsPage() {
  const { activeWorkspace, memberRole } = useWorkspace()
  const queryClient = useQueryClient()
  const workspaceId = activeWorkspace?.id
  const canEdit = Boolean(memberRole && memberRole !== 'viewer')
  const todayIso = todayIstIso()

  const accountsQuery = useWorkspaceAccounts(workspaceId)
  const accounts = accountsQuery.data ?? []
  const investmentAccounts = useMemo(
    () => accounts.filter((a) => a.account_type === 'investment'),
    [accounts],
  )
  const invAccountIds = useMemo(() => investmentAccounts.map((a) => a.id), [investmentAccounts])

  const invQuery = useWorkspaceInvestments(workspaceId, invAccountIds)

  const [currencyFilter, setCurrencyFilter] = useState('')
  const [showClosed, setShowClosed] = useState(false)
  const [addOpen, setAddOpen] = useState(false)
  const [selectedAccountId, setSelectedAccountId] = useState<string | null>(null)
  const [banner, setBanner] = useState<{ kind: 'success' | 'error'; text: string } | null>(null)

  const holdings = useMemo<HoldingItem[]>(() => {
    const detailsById = new Map((invQuery.data?.details ?? []).map((d) => [d.account_id, d]))
    const allValuations = invQuery.data?.valuations ?? []
    const latestMap = latestValuations(allValuations)
    const valsById = new Map<string, Valuation[]>()
    for (const v of allValuations) {
      const list = valsById.get(v.accountId) ?? []
      list.push(v)
      valsById.set(v.accountId, list)
    }
    const transfersMap = invQuery.data?.transfers ?? {}
    const sips = invQuery.data?.sips ?? []
    const goals = invQuery.data?.goals ?? []

    return investmentAccounts.map((account) => {
      const details = detailsById.get(account.id) ?? null
      const accountTransfers = transfersMap[account.id] ?? []
      let valuation: Valuation | null = latestMap.get(account.id) ?? null
      let autoSource: 'interest' | 'nav' | 'manual' = details?.mf_scheme_code ? 'nav' : 'manual'

      // Holdings with an interest rate compute their own accrued value for today.
      if (details?.interest_rate_bps != null) {
        autoSource = 'interest'
        const accrued = accruedValueMinor({
          openingMinor: Number(account.opening_balance_minor),
          openingDate: details.opening_date,
          transfers: accountTransfers,
          rateBps: details.interest_rate_bps,
          compounding: details.compounding,
          maturityDate: details.maturity_date,
          asOfIso: todayIso,
        })
        valuation = {
          accountId: account.id,
          date: todayIso,
          valueMinor: accrued,
        }
      }

      const stats = computeHoldingStats({
        openingMinor: Number(account.opening_balance_minor),
        openingDate: details?.opening_date ?? null,
        transfers: accountTransfers,
        valuation,
        todayIso,
      })

      return {
        account,
        details,
        stats,
        valuations: valsById.get(account.id) ?? [],
        sips: sips.filter((s) => s.transfer_account_id === account.id),
        linkedGoals: goals.filter((g) => g.investment_account_id === account.id),
        autoSource,
      }
    })
  }, [investmentAccounts, invQuery.data, todayIso])

  const currencies = useMemo(
    () => Array.from(new Set(holdings.map((h) => h.account.currency_code))).sort(),
    [holdings],
  )
  const activeCurrency = currencies.includes(currencyFilter)
    ? currencyFilter
    : currencies[0] ?? activeWorkspace?.base_currency ?? 'INR'

  const inCurrency = useMemo(
    () => holdings.filter((h) => h.account.currency_code === activeCurrency),
    [holdings, activeCurrency],
  )
  const activeHoldings = useMemo(
    () => inCurrency.filter((h) => h.details?.status !== 'closed'),
    [inCurrency],
  )
  const closedHoldings = useMemo(
    () => inCurrency.filter((h) => h.details?.status === 'closed'),
    [inCurrency],
  )

  const portfolio = useMemo(
    () => combinePortfolioStats(activeHoldings.map((h) => h.stats)),
    [activeHoldings],
  )

  const allocation = useMemo(() => {
    const byType = new Map<string, number>()
    for (const h of activeHoldings) {
      const key = h.details?.asset_type ?? 'other'
      byType.set(key, (byType.get(key) ?? 0) + Math.max(0, h.stats.currentMinor))
    }
    const total = Array.from(byType.values()).reduce((a, b) => a + b, 0)
    return Array.from(byType.entries())
      .map(([type, minor]) => ({
        type,
        label: assetTypeLabel(type),
        minor,
        share: total > 0 ? minor / total : 0,
      }))
      .sort((a, b) => b.minor - a.minor)
  }, [activeHoldings])

  const upcomingSips = useMemo(() => {
    const allSips = (invQuery.data?.sips ?? []).filter((s) => s.currency_code === activeCurrency)
    return upcomingSipPayments(allSips, 6)
  }, [invQuery.data?.sips, activeCurrency])

  const accountNames = useMemo(() => new Map(accounts.map((a) => [a.id, a.name])), [accounts])
  const selectedHolding = useMemo(
    () => (selectedAccountId ? holdings.find((h) => h.account.id === selectedAccountId) ?? null : null),
    [holdings, selectedAccountId],
  )

  const invalidateAll = async () => {
    if (!workspaceId) return
    await Promise.all([
      queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.investments(workspaceId) }),
      queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.accounts(workspaceId) }),
      queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.transactions(workspaceId) }),
      queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.recurring(workspaceId) }),
      queryClient.invalidateQueries({ queryKey: workspaceQueryKeys.dashboard(workspaceId) }),
    ])
  }

  return (
    <div className="space-y-6">
      <div className="flex flex-wrap items-end justify-between gap-4">
        <div>
          <h1 className="text-2xl font-bold tracking-tight text-ink">Investments</h1>
          <p className="mt-1 text-sm text-ink-soft">
            Stocks, funds, FDs and gold: value, gains, XIRR and SIP step-ups.
          </p>
        </div>
        {canEdit && (
          <button
            type="button"
            onClick={() => setAddOpen(true)}
            className="btn-gradient inline-flex items-center gap-1.5 rounded-full px-4 py-2 text-sm font-semibold"
          >
            <Plus className="h-4 w-4" />
            Add investment
          </button>
        )}
      </div>

      {banner && (
        <div
          className={`flex items-center justify-between gap-3 rounded-2xl border px-4 py-3 text-sm font-medium ${
            banner.kind === 'success'
              ? 'border-emerald-200 bg-emerald-50 text-emerald-800'
              : 'border-red-200 bg-red-50 text-negative'
          }`}
        >
          <div className="flex items-center gap-2">
            {banner.kind === 'success' ? (
              <CheckCircle2 className="h-4 w-4 shrink-0" />
            ) : (
              <AlertCircle className="h-4 w-4 shrink-0" />
            )}
            <span>{banner.text}</span>
          </div>
          <button
            type="button"
            onClick={() => setBanner(null)}
            className="rounded-lg p-1 hover:bg-black/5"
          >
            <X className="h-4 w-4" />
          </button>
        </div>
      )}

      {currencies.length > 1 && (
        <div className="flex items-center gap-2">
          {currencies.map((c) => (
            <button
              key={c}
              type="button"
              onClick={() => setCurrencyFilter(c)}
              className={`rounded-full px-3 py-1 text-xs font-semibold ${
                activeCurrency === c
                  ? 'bg-violet-accent text-white'
                  : 'border border-outline bg-white text-ink-soft hover:text-ink'
              }`}
            >
              {c}
            </button>
          ))}
        </div>
      )}

      {invQuery.isLoading || accountsQuery.isLoading ? (
        <div className="card-surface flex items-center justify-center gap-2 p-10 text-sm text-ink-soft">
          <Loader2 className="h-4 w-4 animate-spin" /> Loading portfolio…
        </div>
      ) : invQuery.isError ? (
        <div className="card-surface p-6 text-center">
          <AlertCircle className="mx-auto h-8 w-8 text-negative" />
          <p className="mt-2 text-sm text-ink">{describeInvestmentError(invQuery.error)}</p>
          <button
            type="button"
            onClick={() => void invQuery.refetch()}
            className="btn-gradient mt-4 rounded-full px-4 py-2 text-sm font-semibold"
          >
            Try again
          </button>
        </div>
      ) : (
        <>
          {/* Portfolio summary */}
          <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
            <div className="card-surface p-5">
              <p className="text-xs font-semibold text-ink-soft">Current value</p>
              <p className="mt-1.5 text-2xl font-bold tabular-nums text-ink">
                {money0(portfolio.currentMinor, activeCurrency)}
              </p>
            </div>
            <div className="card-surface p-5">
              <p className="text-xs font-semibold text-ink-soft">Net invested</p>
              <p className="mt-1.5 text-2xl font-bold tabular-nums text-ink">
                {money0(portfolio.netInvestedMinor, activeCurrency)}
              </p>
            </div>
            <div className="card-surface p-5">
              <p className="text-xs font-semibold text-ink-soft">Total gain</p>
              <p
                className={`mt-1.5 text-2xl font-bold tabular-nums ${
                  portfolio.gainMinor >= 0 ? 'text-positive' : 'text-negative'
                }`}
              >
                {formatMoney(portfolio.gainMinor, activeCurrency, { decimalDigits: 0, showSign: true })}
              </p>
              {portfolio.returnFraction !== null && (
                <p className="mt-1 text-xs font-semibold text-ink-soft">
                  {percentLabel(portfolio.returnFraction)}
                </p>
              )}
            </div>
            <div className="card-surface p-5">
              <p className="text-xs font-semibold text-ink-soft">Portfolio XIRR</p>
              <p className="mt-1.5 text-2xl font-bold tabular-nums text-violet-accent">
                {portfolio.xirr !== null ? percentLabel(portfolio.xirr) : '—'}
              </p>
              {portfolio.unvaluedCount > 0 && (
                <p className="mt-1 text-xs text-ink-soft">
                  {portfolio.unvaluedCount} holding{portfolio.unvaluedCount === 1 ? '' : 's'} at cost
                </p>
              )}
            </div>
          </div>

          {holdings.length === 0 ? (
            <div className="card-surface flex flex-col items-center px-6 py-12 text-center">
              <div className="flex h-12 w-12 items-center justify-center rounded-2xl bg-canvas text-violet-accent">
                <TrendingUp className="h-6 w-6" />
              </div>
              <h2 className="mt-4 text-base font-bold text-ink">No investments yet</h2>
              <p className="mt-1 max-w-md text-sm text-ink-soft">
                {canEdit
                  ? 'Track fixed deposits, PPF, mutual funds, stocks, and gold in one place.'
                  : 'No investments have been added to this workspace yet.'}
              </p>
              {canEdit && (
                <div className="mt-5 flex flex-wrap items-center justify-center gap-2">
                  {['FD', 'PPF', 'Mutual Fund', 'Stock'].map((chip) => (
                    <button
                      key={chip}
                      type="button"
                      onClick={() => setAddOpen(true)}
                      className="inline-flex items-center gap-1.5 rounded-full border border-outline bg-white px-3.5 py-1.5 text-xs font-semibold text-ink transition hover:border-violet-300 hover:bg-canvas"
                    >
                      <Plus className="h-3.5 w-3.5 text-violet-accent" />
                      <span>{chip}</span>
                    </button>
                  ))}
                </div>
              )}
            </div>
          ) : (
            <div className="grid gap-6 lg:grid-cols-12">
              {/* Holdings list */}
              <div className="space-y-3 lg:col-span-8">
                <h2 className="px-1 text-xs font-extrabold tracking-[0.08em] text-ink-soft uppercase">
                  Holdings ({activeHoldings.length})
                </h2>
                <div className="grid gap-4 md:grid-cols-2">
                  {activeHoldings.map((h) => (
                    <button
                      key={h.account.id}
                      type="button"
                      onClick={() => setSelectedAccountId(h.account.id)}
                      className="card-surface w-full p-5 text-left transition hover:-translate-y-0.5 hover:border-violet-200"
                    >
                      <div className="flex items-start justify-between gap-3">
                        <div className="flex min-w-0 items-center gap-3">
                          <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-2xl bg-violet-100 text-violet-accent">
                            <TrendingUp className="h-5 w-5" />
                          </div>
                          <div className="min-w-0">
                            <p className="truncate text-sm font-bold text-ink">{h.account.name}</p>
                            <p className="truncate text-xs text-ink-soft">
                              {assetTypeLabel(h.details?.asset_type)}
                              {h.details?.institution ? ` · ${h.details.institution}` : ''}
                              {h.autoSource === 'interest' ? ' · Auto interest' : ''}
                              {h.autoSource === 'nav' ? ' · NAV' : ''}
                            </p>
                          </div>
                        </div>
                        <div className="shrink-0 text-right tabular-nums">
                          <p className="text-base font-extrabold text-ink">
                            {money0(h.stats.currentMinor, activeCurrency)}
                          </p>
                          {h.stats.gainMinor !== null ? (
                            <p
                              className={`text-xs font-semibold ${
                                h.stats.gainMinor >= 0 ? 'text-positive' : 'text-negative'
                              }`}
                            >
                              {formatMoney(h.stats.gainMinor, activeCurrency, {
                                decimalDigits: 0,
                                showSign: true,
                              })}
                              {h.stats.returnFraction !== null && ` (${percentLabel(h.stats.returnFraction)})`}
                            </p>
                          ) : (
                            <p className="text-[11px] text-ink-soft">No value yet</p>
                          )}
                        </div>
                      </div>
                      {(h.sips.some((s) => s.is_active) || h.linkedGoals.length > 0 || h.stats.xirr !== null) && (
                        <div className="mt-3 flex flex-wrap items-center gap-2 text-[11px]">
                          {h.stats.xirr !== null && (
                            <span className="rounded-lg bg-violet-100 px-2 py-0.5 font-bold text-violet-accent">
                              XIRR {percentLabel(h.stats.xirr)}
                            </span>
                          )}
                          {h.sips.filter((s) => s.is_active).map((s) => (
                            <span
                              key={s.id}
                              className="rounded-lg bg-emerald-100 px-2 py-0.5 font-bold text-emerald-700"
                            >
                              SIP {money0(s.amount_minor, s.currency_code)}/mo
                            </span>
                          ))}
                          {h.linkedGoals.map((g) => (
                            <span
                              key={g.id}
                              className="inline-flex items-center gap-1 rounded-lg bg-sky-100 px-2 py-0.5 font-bold text-sky-800"
                            >
                              <Flag className="h-3 w-3" /> {g.name}
                            </span>
                          ))}
                        </div>
                      )}
                    </button>
                  ))}
                </div>

                {closedHoldings.length > 0 && (
                  <div className="pt-2">
                    <button
                      type="button"
                      onClick={() => setShowClosed((v) => !v)}
                      className="text-xs font-bold text-violet-accent hover:underline"
                    >
                      {showClosed ? 'Hide' : 'Show'} closed holdings ({closedHoldings.length})
                    </button>
                    {showClosed && (
                      <div className="mt-2 grid gap-3 md:grid-cols-2">
                        {closedHoldings.map((h) => (
                          <button
                            key={h.account.id}
                            type="button"
                            onClick={() => setSelectedAccountId(h.account.id)}
                            className="card-surface flex w-full items-center justify-between p-4 text-left opacity-80 hover:opacity-100"
                          >
                            <span className="text-sm font-semibold text-ink">{h.account.name}</span>
                            <span className="text-xs font-semibold text-ink-soft">Closed</span>
                          </button>
                        ))}
                      </div>
                    )}
                  </div>
                )}
              </div>

              {/* Right sidebar: allocation + upcoming SIPs */}
              <div className="space-y-4 lg:col-span-4">
                {allocation.length > 0 && (
                  <div className="card-surface p-5">
                    <h3 className="text-xs font-extrabold tracking-[0.08em] text-ink-soft uppercase">
                      Allocation
                    </h3>
                    <div className="mt-3 space-y-2.5">
                      {allocation.map((item) => (
                        <div key={item.type}>
                          <div className="flex justify-between text-xs">
                            <span className="font-semibold text-ink">{item.label}</span>
                            <span className="tabular-nums text-ink-soft">
                              {Math.round(item.share * 100)}% · {money0(item.minor, activeCurrency)}
                            </span>
                          </div>
                          <div className="mt-1 h-1.5 w-full overflow-hidden rounded-full bg-outline/80">
                            <div
                              className="gradient-primary h-full rounded-full"
                              style={{ width: `${Math.max(2, Math.round(item.share * 100))}%` }}
                            />
                          </div>
                        </div>
                      ))}
                    </div>
                  </div>
                )}

                {upcomingSips.length > 0 && (
                  <div className="card-surface p-5">
                    <h3 className="text-xs font-extrabold tracking-[0.08em] text-ink-soft uppercase">
                      Upcoming SIPs
                    </h3>
                    <div className="mt-3 divide-y divide-outline/70">
                      {upcomingSips.map((p, idx) => (
                        <div key={idx} className="flex items-center justify-between gap-2 py-2.5 text-xs">
                          <div className="min-w-0">
                            <p className="truncate font-semibold text-ink">
                              {p.toAccountId ? accountNames.get(p.toAccountId) ?? 'SIP' : 'SIP'}
                            </p>
                            <p className="text-[11px] text-ink-soft">{formatIsoDate(p.date)}</p>
                          </div>
                          <div className="shrink-0 text-right">
                            <p className="font-bold tabular-nums text-ink">
                              {money0(p.amountMinor, activeCurrency)}
                            </p>
                            {p.steppedUp && (
                              <span className="inline-flex items-center gap-0.5 text-[10px] font-bold text-positive">
                                <ArrowUpRight className="h-3 w-3" /> Step-up
                              </span>
                            )}
                          </div>
                        </div>
                      ))}
                    </div>
                  </div>
                )}
              </div>
            </div>
          )}
        </>
      )}

      <AddInvestmentDrawer
        open={addOpen}
        onClose={() => setAddOpen(false)}
        defaultCurrency={activeCurrency}
        onCreated={(msg) => setBanner({ kind: 'success', text: msg })}
      />

      <InvestmentDetailDrawer
        holding={selectedHolding}
        allAccounts={accounts}
        allGoals={invQuery.data?.goals ?? []}
        canEdit={canEdit}
        onClose={() => setSelectedAccountId(null)}
        onChanged={async (msg) => {
          await invalidateAll()
          setBanner({ kind: 'success', text: msg })
        }}
      />
    </div>
  )
}
