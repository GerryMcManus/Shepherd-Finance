import Foundation
struct Account: Codable, Identifiable, Hashable { var id = UUID(); var name: String; var institution: String; var kind: AccountKind; var balance: Decimal; var isActive = true }
enum AccountKind: String, Codable, CaseIterable { case checking, savings, creditCard, brokerage, retirement, loan }
