export type Json =
  | string
  | number
  | boolean
  | null
  | { [key: string]: Json | undefined }
  | Json[]

export type WorkspaceType = 'personal' | 'family'
export type MemberRole = 'owner' | 'admin' | 'member' | 'viewer'
export type AccountType =
  | 'bank'
  | 'cash'
  | 'wallet'
  | 'credit_card'
  | 'investment'
  | 'loan'
  | 'receivable'
  | 'other'
export type AccountVisibility = 'personal' | 'shared'
export type TransactionType = 'income' | 'expense' | 'transfer'
export type CategoryKind = 'expense' | 'income'
export type PlanScope = 'personal' | 'family'
export type BudgetGroup = 'fixed' | 'flexible' | 'occasional'
export type GoalStatus = 'active' | 'paused' | 'completed'
export type GoalContributionMethod = 'set_aside' | 'moved' | 'invested'
export type RecurringFrequency = 'weekly' | 'monthly' | 'yearly'
export type RecurringRunStatus = 'posted' | 'skipped'
export type LoanKind = 'bank_loan' | 'card_emi' | 'borrowed' | 'lent'
export type LoanStatus = 'active' | 'closed'
export type LoanRateChangeKept = 'emi' | 'tenure'
export type InvestmentAssetType =
  | 'stocks'
  | 'mutual_funds'
  | 'fixed_deposit'
  | 'recurring_deposit'
  | 'ppf_epf_nps'
  | 'gold'
  | 'bonds'
  | 'real_estate'
  | 'crypto'
  | 'other'
export type InvestmentCompounding =
  | 'simple'
  | 'monthly'
  | 'quarterly'
  | 'half_yearly'
  | 'yearly'
export type InvestmentStatus = 'active' | 'closed'

export interface Workspace {
  id: string
  name: string
  base_currency: string
  workspace_type: WorkspaceType
  created_at: string
}

export interface Database {
  public: {
    Tables: {
      profiles: {
        Row: {
          id: string
          display_name: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id: string
          display_name?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          display_name?: string | null
          updated_at?: string
        }
        Relationships: []
      }
      households: {
        Row: {
          id: string
          name: string
          base_currency: string
          workspace_type: WorkspaceType
          personal_owner_user_id: string | null
          created_by: string
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          name: string
          base_currency?: string
          workspace_type?: WorkspaceType
          personal_owner_user_id?: string | null
          created_by: string
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          name?: string
          base_currency?: string
          workspace_type?: WorkspaceType
          personal_owner_user_id?: string | null
          created_by?: string
          created_at?: string
          updated_at?: string
        }
        Relationships: []
      }
      household_members: {
        Row: {
          household_id: string
          user_id: string
          role: MemberRole
          created_at: string
        }
        Insert: {
          household_id: string
          user_id: string
          role: MemberRole
          created_at?: string
        }
        Update: {
          household_id?: string
          user_id?: string
          role?: MemberRole
          created_at?: string
        }
        Relationships: [
          {
            foreignKeyName: 'household_members_household_id_fkey'
            columns: ['household_id']
            isOneToOne: false
            referencedRelation: 'households'
            referencedColumns: ['id']
          },
        ]
      }
      accounts: {
        Row: {
          id: string
          household_id: string
          name: string
          account_type: AccountType
          visibility: AccountVisibility
          owner_user_id: string | null
          currency_code: string
          opening_balance_minor: number
          institution_name: string | null
          last_four: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          household_id: string
          name: string
          account_type: AccountType
          visibility: AccountVisibility
          owner_user_id?: string | null
          currency_code: string
          opening_balance_minor?: number
          institution_name?: string | null
          last_four?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          household_id?: string
          name?: string
          account_type?: AccountType
          visibility?: AccountVisibility
          owner_user_id?: string | null
          currency_code?: string
          opening_balance_minor?: number
          institution_name?: string | null
          last_four?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: 'accounts_household_id_fkey'
            columns: ['household_id']
            isOneToOne: false
            referencedRelation: 'households'
            referencedColumns: ['id']
          },
        ]
      }
      credit_card_details: {
        Row: {
          id: string
          account_id: string
          household_id: string
          credit_limit_minor: number
          statement_closing_day: number
          payment_due_day: number
          entity_scope: PlanScope
          entity_owner_user_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          account_id: string
          household_id: string
          credit_limit_minor: number
          statement_closing_day: number
          payment_due_day: number
          created_at?: string
          updated_at?: string
        }
        Update: {
          credit_limit_minor?: number
          statement_closing_day?: number
          payment_due_day?: number
        }
        Relationships: [
          {
            foreignKeyName: 'credit_card_details_account_id_fkey'
            columns: ['account_id']
            isOneToOne: true
            referencedRelation: 'accounts'
            referencedColumns: ['id']
          },
          {
            foreignKeyName: 'credit_card_details_household_id_fkey'
            columns: ['household_id']
            isOneToOne: false
            referencedRelation: 'households'
            referencedColumns: ['id']
          },
        ]
      }
      categories: {
        Row: {
          id: string
          household_id: string
          name: string
          kind: CategoryKind
          group_name: string | null
          icon: string | null
          sort_order: number
          is_default: boolean
          is_active: boolean
          created_by: string | null
          created_at: string
        }
        Insert: {
          household_id: string
          name: string
          kind: CategoryKind
          group_name?: string | null
          icon?: string | null
          created_by?: string | null
        }
        Update: {
          group_name?: string | null
          icon?: string | null
          sort_order?: number
          is_active?: boolean
        }
        Relationships: [
          {
            foreignKeyName: 'categories_household_id_fkey'
            columns: ['household_id']
            isOneToOne: false
            referencedRelation: 'households'
            referencedColumns: ['id']
          },
        ]
      }
      transactions: {
        Row: {
          id: string
          household_id: string
          transaction_type: TransactionType
          account_id: string
          transfer_account_id: string | null
          amount_minor: number
          currency_code: string
          category_name: string
          description: string | null
          transaction_date: string
          reversal_of_id: string | null
          reversal_reason: string | null
          created_by: string
          created_at: string
        }
        Insert: {
          id?: string
          household_id: string
          transaction_type: TransactionType
          account_id: string
          transfer_account_id?: string | null
          amount_minor: number
          currency_code: string
          category_name: string
          description?: string | null
          transaction_date?: string
          reversal_of_id?: string | null
          reversal_reason?: string | null
          created_by: string
          created_at?: string
        }
        Update: {
          id?: string
          household_id?: string
          transaction_type?: TransactionType
          account_id?: string
          transfer_account_id?: string | null
          amount_minor?: number
          currency_code?: string
          category_name?: string
          description?: string | null
          transaction_date?: string
          reversal_of_id?: string | null
          reversal_reason?: string | null
          created_by?: string
          created_at?: string
        }
        Relationships: [
          {
            foreignKeyName: 'transactions_household_id_fkey'
            columns: ['household_id']
            isOneToOne: false
            referencedRelation: 'households'
            referencedColumns: ['id']
          },
          {
            foreignKeyName: 'transactions_account_id_fkey'
            columns: ['account_id']
            isOneToOne: false
            referencedRelation: 'accounts'
            referencedColumns: ['id']
          },
        ]
      }
      recurring_transactions: {
        Row: {
          id: string
          household_id: string
          transaction_type: TransactionType
          account_id: string
          transfer_account_id: string | null
          amount_minor: number
          currency_code: string
          category_name: string
          description: string | null
          frequency: RecurringFrequency
          interval_count: number
          start_date: string
          end_date: string | null
          next_due_date: string
          anchor_day: number
          auto_post: boolean
          is_active: boolean
          step_up_bps: number | null
          step_up_minor: number | null
          step_up_from: string | null
          created_by: string
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          household_id: string
          transaction_type: TransactionType
          account_id: string
          transfer_account_id?: string | null
          amount_minor: number
          currency_code: string
          category_name: string
          description?: string | null
          frequency: RecurringFrequency
          interval_count?: number
          start_date: string
          end_date?: string | null
          anchor_day?: number
          auto_post?: boolean
          step_up_bps?: number | null
          step_up_minor?: number | null
          step_up_from?: string | null
          created_by: string
        }
        Update: {
          amount_minor?: number
          category_name?: string
          description?: string | null
          frequency?: RecurringFrequency
          interval_count?: number
          end_date?: string | null
          auto_post?: boolean
          is_active?: boolean
        }
        Relationships: [
          {
            foreignKeyName: 'recurring_transactions_household_id_fkey'
            columns: ['household_id']
            isOneToOne: false
            referencedRelation: 'households'
            referencedColumns: ['id']
          },
          {
            foreignKeyName: 'recurring_transactions_account_id_fkey'
            columns: ['account_id']
            isOneToOne: false
            referencedRelation: 'accounts'
            referencedColumns: ['id']
          },
          {
            foreignKeyName: 'recurring_transactions_transfer_account_id_fkey'
            columns: ['transfer_account_id']
            isOneToOne: false
            referencedRelation: 'accounts'
            referencedColumns: ['id']
          },
        ]
      }
      recurring_transaction_runs: {
        Row: {
          id: string
          recurring_id: string
          household_id: string
          occurrence_date: string
          status: RecurringRunStatus
          transaction_id: string | null
          created_by: string | null
          created_at: string
        }
        Insert: {
          id?: string
          recurring_id: string
          household_id: string
          occurrence_date: string
          status: RecurringRunStatus
          transaction_id?: string | null
          created_by?: string | null
          created_at?: string
        }
        Update: {
          status?: RecurringRunStatus
          transaction_id?: string | null
        }
        Relationships: [
          {
            foreignKeyName: 'recurring_transaction_runs_recurring_id_fkey'
            columns: ['recurring_id']
            isOneToOne: false
            referencedRelation: 'recurring_transactions'
            referencedColumns: ['id']
          },
        ]
      }
      loan_details: {
        Row: {
          id: string
          account_id: string
          household_id: string
          kind: LoanKind
          counterparty: string | null
          principal_minor: number
          annual_rate_bps: number
          tenure_months: number | null
          emi_minor: number | null
          start_date: string
          next_due_date: string | null
          pay_from_account_id: string | null
          status: LoanStatus
          notes: string | null
          emi_gst_bps: number | null
          emi_auto_bill: boolean | null
          sanctioned_minor: number | null
          daily_interest: boolean
          interest_only: boolean
          created_by: string
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          account_id: string
          household_id: string
          kind: LoanKind
          counterparty?: string | null
          principal_minor: number
          annual_rate_bps?: number
          tenure_months?: number | null
          emi_minor?: number | null
          start_date: string
          next_due_date?: string | null
          pay_from_account_id?: string | null
          notes?: string | null
          created_by: string
        }
        Update: {
          counterparty?: string | null
          annual_rate_bps?: number
          tenure_months?: number | null
          emi_minor?: number | null
          next_due_date?: string | null
          pay_from_account_id?: string | null
          status?: LoanStatus
          notes?: string | null
          sanctioned_minor?: number | null
          daily_interest?: boolean
          interest_only?: boolean
        }
        Relationships: [
          {
            foreignKeyName: 'loan_details_account_id_fkey'
            columns: ['account_id']
            isOneToOne: true
            referencedRelation: 'accounts'
            referencedColumns: ['id']
          },
          {
            foreignKeyName: 'loan_details_household_id_fkey'
            columns: ['household_id']
            isOneToOne: false
            referencedRelation: 'households'
            referencedColumns: ['id']
          },
        ]
      }
      loan_disbursements: {
        Row: {
          id: string
          account_id: string
          household_id: string
          paid_on: string
          amount_minor: number
          before_app: boolean
          transaction_id: string | null
          created_by: string
          created_at: string
        }
        Insert: {
          id?: string
          account_id: string
          household_id: string
          paid_on: string
          amount_minor: number
          before_app?: boolean
          transaction_id?: string | null
          created_by: string
        }
        Update: {
          amount_minor?: number
        }
        Relationships: [
          {
            foreignKeyName: 'loan_disbursements_account_id_fkey'
            columns: ['account_id']
            isOneToOne: false
            referencedRelation: 'loan_details'
            referencedColumns: ['account_id']
          },
        ]
      }
      loan_rate_changes: {
        Row: {
          id: string
          account_id: string
          household_id: string
          effective_date: string
          old_rate_bps: number
          new_rate_bps: number
          kept: LoanRateChangeKept
          old_emi_minor: number | null
          new_emi_minor: number | null
          old_tenure_months: number | null
          new_tenure_months: number | null
          created_by: string
          created_at: string
        }
        Insert: {
          id?: string
          account_id: string
          household_id: string
          effective_date: string
          old_rate_bps: number
          new_rate_bps: number
          kept: LoanRateChangeKept
          old_emi_minor?: number | null
          new_emi_minor?: number | null
          old_tenure_months?: number | null
          new_tenure_months?: number | null
          created_by: string
        }
        Update: {
          new_rate_bps?: number
        }
        Relationships: [
          {
            foreignKeyName: 'loan_rate_changes_account_id_fkey'
            columns: ['account_id']
            isOneToOne: false
            referencedRelation: 'accounts'
            referencedColumns: ['id']
          },
        ]
      }
      card_emi_months: {
        Row: {
          id: string
          account_id: string
          household_id: string
          number: number
          due_date: string
          principal_minor: number
          interest_minor: number
          gst_minor: number
          before_app: boolean
          billed_at: string | null
          principal_tx: string | null
          interest_tx: string | null
          gst_tx: string | null
        }
        Insert: {
          id?: string
          account_id: string
          household_id: string
          number: number
          due_date: string
          principal_minor: number
          interest_minor: number
          gst_minor?: number
          before_app?: boolean
        }
        Update: {
          billed_at?: string | null
        }
        Relationships: [
          {
            foreignKeyName: 'card_emi_months_account_id_fkey'
            columns: ['account_id']
            isOneToOne: false
            referencedRelation: 'accounts'
            referencedColumns: ['id']
          },
        ]
      }
      investment_details: {
        Row: {
          id: string
          account_id: string
          household_id: string
          asset_type: InvestmentAssetType
          institution: string | null
          opening_date: string | null
          status: InvestmentStatus
          notes: string | null
          interest_rate_bps: number | null
          compounding: InvestmentCompounding | null
          maturity_date: string | null
          mf_scheme_code: string | null
          mf_scheme_name: string | null
          units: number | null
          created_by: string
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          account_id: string
          household_id: string
          asset_type?: InvestmentAssetType
          institution?: string | null
          opening_date?: string | null
          notes?: string | null
          interest_rate_bps?: number | null
          compounding?: InvestmentCompounding | null
          maturity_date?: string | null
          mf_scheme_code?: string | null
          mf_scheme_name?: string | null
          units?: number | null
          created_by: string
        }
        Update: {
          asset_type?: InvestmentAssetType
          institution?: string | null
          opening_date?: string | null
          status?: InvestmentStatus
          notes?: string | null
          interest_rate_bps?: number | null
          compounding?: InvestmentCompounding | null
          maturity_date?: string | null
          mf_scheme_code?: string | null
          mf_scheme_name?: string | null
          units?: number | null
        }
        Relationships: [
          {
            foreignKeyName: 'investment_details_account_id_fkey'
            columns: ['account_id']
            isOneToOne: true
            referencedRelation: 'accounts'
            referencedColumns: ['id']
          },
          {
            foreignKeyName: 'investment_details_household_id_fkey'
            columns: ['household_id']
            isOneToOne: false
            referencedRelation: 'households'
            referencedColumns: ['id']
          },
        ]
      }
      investment_valuations: {
        Row: {
          id: string
          account_id: string
          household_id: string
          as_of_date: string
          value_minor: number
          created_by: string
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          account_id: string
          household_id: string
          as_of_date: string
          value_minor: number
          created_by: string
        }
        Update: {
          value_minor?: number
        }
        Relationships: [
          {
            foreignKeyName: 'investment_valuations_account_id_fkey'
            columns: ['account_id']
            isOneToOne: false
            referencedRelation: 'accounts'
            referencedColumns: ['id']
          },
        ]
      }
      budgets: {
        Row: {
          id: string
          household_id: string
          category_name: string
          currency_code: string
          limit_minor: number
          month_start: string
          plan_scope: PlanScope
          owner_user_id: string | null
          rollover_enabled: boolean
          budget_group: BudgetGroup
          target_minor: number | null
          target_date: string | null
          created_by: string
          created_at: string
        }
        Insert: {
          id?: string
          household_id: string
          category_name: string
          currency_code: string
          limit_minor: number
          month_start: string
          plan_scope?: PlanScope
          owner_user_id?: string | null
          rollover_enabled?: boolean
          budget_group?: BudgetGroup
          target_minor?: number | null
          target_date?: string | null
          created_by: string
          created_at?: string
        }
        Update: {
          id?: string
          household_id?: string
          category_name?: string
          currency_code?: string
          limit_minor?: number
          month_start?: string
          plan_scope?: PlanScope
          owner_user_id?: string | null
          rollover_enabled?: boolean
          budget_group?: BudgetGroup
          target_minor?: number | null
          target_date?: string | null
          created_by?: string
          created_at?: string
        }
        Relationships: [
          {
            foreignKeyName: 'budgets_household_id_fkey'
            columns: ['household_id']
            isOneToOne: false
            referencedRelation: 'households'
            referencedColumns: ['id']
          },
        ]
      }
      income_plans: {
        Row: {
          id: string
          household_id: string
          month_start: string
          currency_code: string
          planned_minor: number
          plan_scope: PlanScope
          owner_user_id: string | null
          created_by: string
          created_at: string
        }
        Insert: {
          id?: string
          household_id: string
          month_start: string
          currency_code: string
          planned_minor: number
          plan_scope?: PlanScope
          owner_user_id?: string | null
          created_by: string
        }
        Update: {
          planned_minor?: number
        }
        Relationships: [
          {
            foreignKeyName: 'income_plans_household_id_fkey'
            columns: ['household_id']
            isOneToOne: false
            referencedRelation: 'households'
            referencedColumns: ['id']
          },
        ]
      }
      savings_goals: {
        Row: {
          id: string
          household_id: string
          name: string
          description: string | null
          target_amount_minor: number
          current_amount_minor: number
          currency_code: string
          target_date: string | null
          status: GoalStatus
          plan_scope: PlanScope
          owner_user_id: string | null
          investment_account_id: string | null
          created_by: string
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          household_id: string
          name: string
          description?: string | null
          target_amount_minor: number
          current_amount_minor?: number
          currency_code: string
          target_date?: string | null
          status?: GoalStatus
          plan_scope?: PlanScope
          owner_user_id?: string | null
          investment_account_id?: string | null
          created_by: string
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          household_id?: string
          name?: string
          description?: string | null
          target_amount_minor?: number
          current_amount_minor?: number
          currency_code?: string
          target_date?: string | null
          status?: GoalStatus
          plan_scope?: PlanScope
          owner_user_id?: string | null
          investment_account_id?: string | null
          created_by?: string
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: 'savings_goals_household_id_fkey'
            columns: ['household_id']
            isOneToOne: false
            referencedRelation: 'households'
            referencedColumns: ['id']
          },
          {
            foreignKeyName: 'savings_goals_investment_account_id_fkey'
            columns: ['investment_account_id']
            isOneToOne: false
            referencedRelation: 'accounts'
            referencedColumns: ['id']
          },
        ]
      }
      goal_contributions: {
        Row: {
          id: string
          goal_id: string
          household_id: string
          amount_minor: number
          contribution_date: string
          note: string | null
          account_id: string | null
          method: GoalContributionMethod | null
          transaction_id: string | null
          created_by: string
          created_at: string
        }
        Insert: {
          id?: string
          goal_id: string
          household_id: string
          amount_minor: number
          contribution_date?: string
          note?: string | null
          account_id?: string | null
          method?: GoalContributionMethod | null
          transaction_id?: string | null
          created_by: string
          created_at?: string
        }
        Update: {
          id?: string
          goal_id?: string
          household_id?: string
          amount_minor?: number
          contribution_date?: string
          note?: string | null
          account_id?: string | null
          method?: GoalContributionMethod | null
          transaction_id?: string | null
          created_by?: string
          created_at?: string
        }
        Relationships: [
          {
            foreignKeyName: 'goal_contributions_goal_household_fk'
            columns: ['goal_id', 'household_id']
            isOneToOne: false
            referencedRelation: 'savings_goals'
            referencedColumns: ['id', 'household_id']
          },
          {
            foreignKeyName: 'goal_contributions_account_id_fkey'
            columns: ['account_id']
            isOneToOne: false
            referencedRelation: 'accounts'
            referencedColumns: ['id']
          },
          {
            foreignKeyName: 'goal_contributions_transaction_id_fkey'
            columns: ['transaction_id']
            isOneToOne: false
            referencedRelation: 'transactions'
            referencedColumns: ['id']
          },
        ]
      }
      goal_milestones: {
        Row: {
          id: string
          goal_id: string
          household_id: string
          title: string
          target_amount_minor: number
          target_date: string | null
          sort_order: number
          created_by: string
          created_at: string
        }
        Insert: {
          id?: string
          goal_id: string
          household_id: string
          title: string
          target_amount_minor: number
          target_date?: string | null
          sort_order?: number
          created_by: string
        }
        Update: never
        Relationships: [
          {
            foreignKeyName: 'goal_milestones_goal_household_fk'
            columns: ['goal_id', 'household_id']
            isOneToOne: false
            referencedRelation: 'savings_goals'
            referencedColumns: ['id', 'household_id']
          },
        ]
      }
      app_release: {
        Row: {
          only_row: boolean
          version_code: number
          version_name: string
          download_url: string
          notes: string | null
          updated_at: string
        }
        Insert: {
          only_row?: boolean
          version_code: number
          version_name: string
          download_url: string
          notes?: string | null
          updated_at?: string
        }
        Update: {
          only_row?: boolean
          version_code?: number
          version_name?: string
          download_url?: string
          notes?: string | null
          updated_at?: string
        }
        Relationships: []
      }
      fire_plans: {
        Row: {
          id: string
          household_id: string
          plan_scope: PlanScope
          owner_user_id: string | null
          currency_code: string
          monthly_expenses_minor: number
          current_corpus_minor: number
          monthly_investment_minor: number
          expected_return_percent: number
          inflation_percent: number
          withdrawal_rate_percent: number
          annual_investment_step_up_percent: number
          created_by: string
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          household_id: string
          plan_scope?: PlanScope
          owner_user_id?: string | null
          currency_code: string
          monthly_expenses_minor?: number
          current_corpus_minor?: number
          monthly_investment_minor?: number
          expected_return_percent?: number
          inflation_percent?: number
          withdrawal_rate_percent?: number
          annual_investment_step_up_percent?: number
          created_by: string
          created_at?: string
          updated_at?: string
        }
        Update: {
          monthly_expenses_minor?: number
          current_corpus_minor?: number
          monthly_investment_minor?: number
          expected_return_percent?: number
          inflation_percent?: number
          withdrawal_rate_percent?: number
          annual_investment_step_up_percent?: number
          updated_at?: string
        }
        Relationships: []
      }
      category_rules: {
        Row: {
          id: string
          household_id: string
          pattern: string
          kind: 'expense' | 'income'
          category_name: string
          created_by: string
          created_at: string
        }
        Insert: {
          id?: string
          household_id: string
          pattern: string
          kind: 'expense' | 'income'
          category_name: string
          created_by: string
          created_at?: string
        }
        Update: {
          category_name?: string
        }
        Relationships: []
      }
      statement_imports: {
        Row: {
          id: string
          household_id: string
          account_id: string
          file_name: string | null
          rows_in_file: number
          imported_count: number
          duplicate_count: number
          skipped_count: number
          imported_expense_minor: number
          imported_income_minor: number
          created_by: string
          created_at: string
        }
        Insert: {
          id?: string
          household_id: string
          account_id: string
          file_name?: string | null
          rows_in_file: number
          imported_count: number
          duplicate_count: number
          skipped_count: number
          imported_expense_minor: number
          imported_income_minor: number
          created_by: string
          created_at?: string
        }
        Update: {
          file_name?: string | null
        }
        Relationships: []
      }
      fx_rates: {
        Row: {
          rate_date: string
          base_currency: string
          quote_currency: string
          rate: number
          provider: string
          fetched_at: string
        }
        Insert: {
          rate_date: string
          base_currency: string
          quote_currency: string
          rate: number
          provider?: string
          fetched_at?: string
        }
        Update: {
          rate_date?: string
          base_currency?: string
          quote_currency?: string
          rate?: number
          provider?: string
          fetched_at?: string
        }
        Relationships: []
      }
      credit_card_statements: {
        Row: {
          id: string
          account_id: string
          household_id: string
          statement_period_start: string
          statement_period_end: string
          statement_date: string
          payment_due_date: string
          total_amount_minor: number
          minimum_due_minor: number
          currency_code: string
          notes: string | null
          entity_scope: 'personal' | 'family'
          entity_owner_user_id: string | null
          created_by: string
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          account_id: string
          household_id: string
          statement_period_start: string
          statement_period_end: string
          statement_date: string
          payment_due_date: string
          total_amount_minor: number
          minimum_due_minor: number
          currency_code: string
          notes?: string | null
          entity_scope: 'personal' | 'family'
          entity_owner_user_id?: string | null
          created_by: string
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          account_id?: string
          household_id?: string
          statement_period_start?: string
          statement_period_end?: string
          statement_date?: string
          payment_due_date?: string
          total_amount_minor?: number
          minimum_due_minor?: number
          currency_code?: string
          notes?: string | null
          entity_scope?: 'personal' | 'family'
          entity_owner_user_id?: string | null
          created_by?: string
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: 'credit_card_statements_account_id_fkey'
            columns: ['account_id']
            isOneToOne: false
            referencedRelation: 'accounts'
            referencedColumns: ['id']
          },
        ]
      }
      account_change_history: {
        Row: {
          id: number
          household_id: string
          account_id: string
          actor_user_id: string | null
          changed_at: string
          old_name: string | null
          new_name: string | null
          old_institution_name: string | null
          new_institution_name: string | null
          old_last_four: string | null
          new_last_four: string | null
          old_opening_balance_minor: number | null
          new_opening_balance_minor: number | null
        }
        Insert: {
          id?: never
          household_id: string
          account_id: string
          actor_user_id?: string | null
          changed_at?: string
          old_name?: string | null
          new_name?: string | null
          old_institution_name?: string | null
          new_institution_name?: string | null
          old_last_four?: string | null
          new_last_four?: string | null
          old_opening_balance_minor?: number | null
          new_opening_balance_minor?: number | null
        }
        Update: {
          id?: never
          household_id?: string
          account_id?: string
          actor_user_id?: string | null
          changed_at?: string
          old_name?: string | null
          new_name?: string | null
          old_institution_name?: string | null
          new_institution_name?: string | null
          old_last_four?: string | null
          new_last_four?: string | null
          old_opening_balance_minor?: number | null
          new_opening_balance_minor?: number | null
        }
        Relationships: []
      }
      credit_card_statement_payments: {
        Row: {
          id: string
          statement_id: string
          transaction_id: string
          account_id: string
          household_id: string
          allocated_amount_minor: number
          created_by: string
          created_at: string
        }
        Insert: {
          id?: string
          statement_id: string
          transaction_id: string
          account_id: string
          household_id: string
          allocated_amount_minor: number
          created_by: string
          created_at?: string
        }
        Update: {
          id?: string
          statement_id?: string
          transaction_id?: string
          account_id?: string
          household_id?: string
          allocated_amount_minor?: number
          created_by?: string
          created_at?: string
        }
        Relationships: [
          {
            foreignKeyName: 'credit_card_statement_payments_statement_id_fkey'
            columns: ['statement_id']
            isOneToOne: false
            referencedRelation: 'credit_card_statements'
            referencedColumns: ['id']
          },
          {
            foreignKeyName: 'credit_card_statement_payments_transaction_id_fkey'
            columns: ['transaction_id']
            isOneToOne: false
            referencedRelation: 'transactions'
            referencedColumns: ['id']
          },
        ]
      }
    }
    Views: {
      account_balances: {
        Row: {
          id: string
          household_id: string
          name: string
          account_type: AccountType
          visibility: AccountVisibility
          owner_user_id: string | null
          currency_code: string
          opening_balance_minor: number
          current_balance_minor: number
          institution_name: string | null
          last_four: string | null
          created_at: string
          updated_at: string
        }
        Relationships: []
      }
      credit_card_statement_summary: {
        Row: {
          id: string
          account_id: string
          household_id: string
          statement_period_start: string
          statement_period_end: string
          statement_date: string
          payment_due_date: string
          total_amount_minor: number
          minimum_due_minor: number
          currency_code: string
          notes: string | null
          created_at: string
          updated_at: string
          paid_minor: number
          remaining_minor: number
          minimum_paid: boolean
          last_payment_date: string | null
          status: 'paid' | 'overdue' | 'partially_paid' | 'unpaid'
        }
        Relationships: []
      }
      credit_card_unallocated_payments: {
        Row: {
          transaction_id: string
          household_id: string
          card_account_id: string
          source_account_id: string
          amount_minor: number
          currency_code: string
          transaction_date: string
          description: string | null
          unallocated_minor: number
        }
        Relationships: []
      }
    }
    Functions: {
      create_household: {
        Args: {
          p_name: string
          p_base_currency?: string
        }
        Returns: string
      }
      household_member_names: {
        Args: { p_household_id: string }
        Returns: { user_id: string; display_name: string }[]
      }
      household_pending_invites: {
        Args: { p_household_id: string }
        Returns: {
          id: string
          invite_email: string
          invited_role: Exclude<MemberRole, 'owner'>
          expires_at: string
        }[]
      }
      invite_household_member: {
        Args: {
          p_household_id: string
          p_email: string
          p_role?: Exclude<MemberRole, 'owner'>
        }
        Returns: undefined
      }
      cancel_household_invite: {
        Args: { p_invite_id: string }
        Returns: undefined
      }
      set_household_member_role: {
        Args: {
          p_household_id: string
          p_user_id: string
          p_role: MemberRole
        }
        Returns: undefined
      }
      remove_household_member: {
        Args: {
          p_household_id: string
          p_user_id: string
        }
        Returns: undefined
      }
      leave_household: {
        Args: { p_household_id: string }
        Returns: undefined
      }
      record_goal_contribution: {
        Args: {
          p_goal_id: string
          p_amount_minor: number
          p_contribution_date: string
          p_note?: string | null
          p_method?: GoalContributionMethod | null
          p_from_account_id?: string | null
          p_to_account_id?: string | null
        }
        Returns: string
      }
      remove_goal_contribution: {
        Args: { p_contribution_id: string }
        Returns: undefined
      }
      update_account_details: {
        Args: {
          p_account_id: string
          p_name: string
          p_institution_name: string | null
          p_last_four: string | null
          p_opening_balance_minor: number
        }
        Returns: undefined
      }
      ensure_categories: {
        Args: { p_household_id: string }
        Returns: number
      }
      reverse_transaction: {
        Args: {
          p_transaction_id: string
          p_reason: string
        }
        Returns: string
      }
      set_transaction_category: {
        Args: {
          p_transaction_id: string
          p_category: string
        }
        Returns: undefined
      }
      split_transaction: {
        Args: {
          p_transaction_id: string
          p_entries: Json
        }
        Returns: number
      }
      post_due_recurring_transactions: {
        Args: { p_household_id: string }
        Returns: number
      }
      confirm_recurring_occurrence: {
        Args: {
          p_id: string
          p_amount_minor?: number | null
          p_expected_date?: string | null
        }
        Returns: string
      }
      skip_recurring_occurrence: {
        Args: { p_id: string }
        Returns: string
      }
      create_loan: {
        Args: {
          p_household_id: string
          p_name: string
          p_kind: LoanKind
          p_currency: string
          p_outstanding_minor: number
          p_principal_minor: number
          p_annual_rate_bps: number
          p_tenure_months: number | null
          p_emi_minor: number | null
          p_start_date: string
          p_next_due_date: string | null
          p_pay_from_account_id: string | null
          p_counterparty: string | null
          p_notes: string | null
        }
        Returns: string
      }
      create_part_loan: {
        Args: {
          p_household_id: string
          p_name: string
          p_currency: string
          p_outstanding_minor: number
          p_principal_minor: number
          p_sanctioned_minor: number | null
          p_annual_rate_bps: number
          p_tenure_months: number | null
          p_emi_minor: number | null
          p_start_date: string
          p_next_due_date: string | null
          p_pay_from_account_id: string | null
          p_counterparty: string | null
          p_notes: string | null
          p_daily_interest: boolean
          p_interest_only: boolean
          p_payouts: Json
          p_rates: Json
        }
        Returns: string
      }
      add_loan_disbursement: {
        Args: {
          p_account_id: string
          p_paid_on: string
          p_amount_minor: number
          p_into_account_id: string | null
          p_new_emi_minor?: number | null
        }
        Returns: string
      }
      remove_loan_disbursement: {
        Args: { p_disbursement_id: string }
        Returns: undefined
      }
      record_loan_rate_change: {
        Args: {
          p_account_id: string
          p_effective_date: string
          p_new_rate_bps: number
          p_kept: LoanRateChangeKept
          p_new_emi_minor: number | null
          p_new_tenure_months: number | null
        }
        Returns: string
      }
      create_card_emi: {
        Args: {
          p_household_id: string
          p_card_account_id: string
          p_name: string
          p_annual_rate_bps: number
          p_gst_bps: number
          p_months: Json
          p_take_off_card?: boolean
        }
        Returns: string
      }
      bill_due_card_emis: {
        Args: { p_household_id: string }
        Returns: number
      }
      set_card_emi_month: {
        Args: {
          p_account_id: string
          p_number: number
          p_principal_minor: number
          p_interest_minor: number
          p_gst_minor: number
        }
        Returns: undefined
      }
      set_card_emi_gst: {
        Args: {
          p_account_id: string
          p_gst_bps: number
        }
        Returns: undefined
      }
      create_investment: {
        Args: {
          p_household_id: string
          p_name: string
          p_asset_type: InvestmentAssetType
          p_currency: string
          p_invested_minor: number
          p_opening_date: string | null
          p_institution: string | null
          p_notes: string | null
          p_value_minor: number | null
          p_value_date: string | null
        }
        Returns: string
      }
      set_goal_investment: {
        Args: {
          p_goal_id: string
          p_account_id: string | null
        }
        Returns: undefined
      }
      monthly_balance_changes: {
        Args: {
          p_household_id: string
          p_today: string
        }
        Returns: Json
      }
      allocate_statement_payment: {
        Args: {
          p_statement_id: string
          p_transaction_id: string
          p_amount_minor: number
        }
        Returns: undefined
      }
      remove_statement_payment: {
        Args: {
          p_payment_id: string
        }
        Returns: undefined
      }
      my_household_invites: {
        Args: Record<string, never>
        Returns: {
          id: string
          household_name: string
          invited_role: string
          invited_by_name: string | null
          expires_at: string
        }[]
      }
      answer_household_invite: {
        Args: {
          p_invite_id: string
          p_join: boolean
        }
        Returns: string | null
      }
      accept_household_invite: {
        Args: {
          p_token: string
        }
        Returns: string
      }
    }
    Enums: Record<string, never>
    CompositeTypes: Record<string, never>
  }
}
