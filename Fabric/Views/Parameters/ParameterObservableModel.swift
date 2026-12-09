//
//  ParameterViewModel.swift
//  Fabric
//
//  Created by Anton Marini on 10/12/25.
//

import Foundation
import Combine
import Observation

import Foundation
import Combine
import Observation

@Observable
final class ParameterObservableModel<Value: Equatable>
{
    var uiValue: Value
    {
        didSet
        {
            guard !applyingEngine else { return }
            if getValue() != uiValue
            {
                applyingUI = true
                setValue(uiValue)
                applyingUI = false
                // A setter may hold the value to a range, and an unchanged parameter publishes
                // nothing, so show what the parameter holds rather than what was typed.
                let held = getValue()
                if held != uiValue { uiValue = held }
            }
        }
    }

    @ObservationIgnored let label: String
    @ObservationIgnored private let getValue: () -> Value
    @ObservationIgnored private let setValue: (Value) -> Void

    @ObservationIgnored private var publisher: PassthroughSubject<Value, Never>
    @ObservationIgnored private var sub: AnyCancellable?
    @ObservationIgnored private var applyingEngine = false
    @ObservationIgnored private var applyingUI = false

    init(label: String,
         get: @escaping () -> Value,
         set: @escaping (Value) -> Void,
    publisher: PassthroughSubject<Value, Never>)
    {
        self.label = label
        self.getValue = get
        self.setValue = set
        self.uiValue = get()
        self.publisher = publisher
        
        self.attach()
    }
    
    func attach()
    {
        sub = publisher
            .receive(on: DispatchQueue.main)
            .throttle(for: .milliseconds(16), scheduler: RunLoop.main, latest: true)
            .removeDuplicates()
            .sink { [weak self] newVal in
                guard let self, !self.applyingUI else { return }
                self.applyingEngine = true
                if self.uiValue != newVal { self.uiValue = newVal }
                self.applyingEngine = false
            }
    }
    
    func detach()
    {
        sub?.cancel()
    }

    deinit { sub?.cancel() }
}
