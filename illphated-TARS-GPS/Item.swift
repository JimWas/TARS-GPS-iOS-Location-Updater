//
//  Item.swift
//  illphated-TARS-GPS
//
//  Created by Jim Washkau on 1/25/26.
//

import Foundation
import SwiftData

@Model
final class Item {
    var timestamp: Date
    
    init(timestamp: Date) {
        self.timestamp = timestamp
    }
}
