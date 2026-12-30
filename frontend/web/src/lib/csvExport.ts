/**
 * CSV export helpers ported from frontend/app/lib/services/report_export.dart.
 * Always quotes every cell and prefixes UTF-8 BOM (\uFEFF) so Excel reads ₹
 * and Indian names correctly.
 */

import type { AccountBalanceRow, TransactionRow } from './workspaceData'

export function csvCell(value: unknown): string {
  const text = value == null ? '' : String(value)
  return `"${text.replace(/"/g, '""')}"`
}

export function buildCsvContent(rows: unknown[][]): string {
  const body = rows.map((row) => row.map(csvCell).join(',')).join('\r\n')
  return `\uFEFF${body}`
}

export function sanitizeCsvFileName(name: string): string {
  return name.replace(/[^A-Za-z0-9 ._-]/g, '').trim() || 'transactions'
}

export function downloadTransactionsCsv(params: {
  workspaceName: string
  dateLabel: string
  transactions: TransactionRow[]
  reversedIds: Set<string>
  accounts: AccountBalanceRow[]
}): number {
  const accountNames = new Map<string, string>()
  for (const a of params.accounts) {
    accountNames.set(a.id, a.name)
  }

  const rows: unknown[][] = [
    [
      'Date',
      'Type',
      'Status',
      'Category',
      'Description',
      'From account',
      'To account',
      'Amount',
      'Currency',
    ],
    ...params.transactions.map((tx) => {
      const status =
        tx.reversal_of_id !== null
          ? 'Reversal'
          : params.reversedIds.has(tx.id)
            ? 'Reversed'
            : 'Active'
      return [
        tx.transaction_date,
        tx.transaction_type,
        status,
        tx.category_name,
        tx.description ?? '',
        accountNames.get(tx.account_id) ?? '',
        tx.transfer_account_id ? (accountNames.get(tx.transfer_account_id) ?? '') : '',
        (Number(tx.amount_minor) / 100).toFixed(2),
        tx.currency_code,
      ]
    }),
  ]

  const csv = buildCsvContent(rows)
  const blob = new Blob([csv], { type: 'text/csv;charset=utf-8;' })
  const url = URL.createObjectURL(blob)
  const link = document.createElement('a')
  link.href = url
  link.download = `${sanitizeCsvFileName(`${params.workspaceName} transactions ${params.dateLabel}`)}.csv`
  document.body.appendChild(link)
  link.click()
  document.body.removeChild(link)
  URL.revokeObjectURL(url)
  return params.transactions.length
}
