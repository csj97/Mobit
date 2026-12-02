//
//  UserDataMigration.swift
//  Mobit
//
//  Created by 조성재 on 7/10/26.
//

import Foundation

enum UserDataMigration {
  static func migrateFavoritePairs(from legacy: [String]) -> [FavoritePair] {
    legacy.map {
      FavoritePair(displayMarket: $0, exchange: .upbit)
    }
  }

  static func migrateUserInformationStore(
    from legacy: MobitUserInformation
  ) -> [String: MobitUserInformation] {
    [Exchange.upbit.rawValue: legacy]
  }
}
