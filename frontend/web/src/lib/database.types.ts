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
export type PlanScope = 'personal' | 'family'
export type BudgetGroup = 'fixed' | 'flexible' | 'occasional'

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
    }
    Functions: {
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
    }
    Enums: Record<string, never>
    CompositeTypes: Record<string, never>
  }
}
