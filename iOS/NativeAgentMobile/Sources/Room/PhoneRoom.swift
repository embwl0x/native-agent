import NativeAgentShared
import Observation
import SwiftUI
import UIKit
// Blueprint: | `PhoneRoom.swift` | The phone's one screen: the conversation, its drawer, and what is opened whole over it, or beside it on a wide screen; one stack holds what is open whatever the width, one mover at a time brings the screen to it, a thing is in front once it has appeared, and closing goes back to what was under it |

@MainActor @Observable
final class PhoneRoom {
    static let shared = PhoneRoom()

    enum Ask { case compose, attach, talk, stop, about(InHand) }

    static let columnWidth: CGFloat = 320
    private static let roomForThree: CGFloat = 1_080
    private static let mainKey = "NativeAgentMobile.mainConversation"

    weak var composer: ChatBox?
    var isDrawerOpen = false
    var drawerDrag: CGFloat = 0
    var width: CGFloat = 0 { didSet { putDrawerAwayWhereItStands() } }
    var notified: NotifiedChat?
    private(set) var isWide = false
    private(set) var opened: [PhoneThing] = []
    private(set) var covering: UUID?
    @ObservationIgnored var answer: ((Ask, ChatBox.Destination) -> Void)?
    var isSearchAsked = false
    var spots: [MadeThing.Mark: InHand.Spot] = [:]
    @ObservationIgnored var dress: (AnyView) -> AnyView = { $0 }
    @ObservationIgnored private var hosts: [PhoneThingHost] = []
    @ObservationIgnored private var move = Move.none
    @ObservationIgnored private var grows: (thing: UUID, from: Weak)?
    @ObservationIgnored private var turns = false
    @ObservationIgnored private var arrivals: [UUID: [@MainActor () -> Void]] = [:]
    @ObservationIgnored private var onceBare: [@MainActor () -> Void] = []

    private enum Move { case none, ours, theirs }

    private struct Weak { weak var view: UIView? }

    static var mainConversation: String? {
        get { UserDefaults.standard.string(forKey: mainKey) }
        set { if newValue != mainConversation { UserDefaults.standard.set(newValue, forKey: mainKey) } }
    }

    var front: PhoneThing? { opened.last }
    var showsDrawerColumn: Bool { isWide && (opened.isEmpty || width >= Self.roomForThree) }
    var drawerWidth: CGFloat { min(360, max(280, width * 0.88)) }

    var group: NAMobileSnapshotGroup? {
        if let front { return front.group }
        return isDrawerOpen || isWide ? .desk : nil
    }

    func open(_ thing: PhoneThing, from source: UIView? = nil, arrived: (@MainActor () -> Void)? = nil) {
        if let front, front.isSame(as: thing) {
            guard let arrived else { return }
            if isWide || covering == front.id { arrived() } else { arrivals[front.id, default: []].append(arrived) }
            return
        }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        if let arrived { arrivals[thing.id] = [arrived] }
        onceBare = []
        guard !isWide else {
            NativeAgentMotion.show(.arrived) {
                opened.append(thing)
                isDrawerOpen = false
                drawerDrag = 0
            }
            tellArrived(thing.id)
            return
        }
        opened.append(thing)
        grows = (thing.id, Weak(view: source))
        settle()
    }

    func close(_ thing: PhoneThing) {
        if isWide {
            NativeAgentMotion.show(.left) {
                opened.removeAll { $0.id == thing.id }
                putDrawerAwayWhereItStands()
            }
        } else {
            opened.removeAll { $0.id == thing.id }
            settle()
        }
    }

    func toConversation(then: (@MainActor () -> Void)? = nil) {
        if !isWide { opened = [] }
        slideDrawer(open: false)
        if let then { onceBare.append(then) }
        settle()
    }

    private func putDrawerAwayWhereItStands() {
        guard showsDrawerColumn, isDrawerOpen || drawerDrag != 0 else { return }
        isDrawerOpen = false
        drawerDrag = 0
    }

    func slideDrawer(open: Bool) {
        guard isDrawerOpen != open || drawerDrag != 0, !(open && showsDrawerColumn) else { return }
        if open { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        NativeAgentMotion.show(.moved) {
            isDrawerOpen = open
            drawerDrag = 0
        }
    }

    func ask(_ ask: Ask) {
        if case .compose = ask { composer?.restore() }
        guard let target = composer?.destination() else { return }
        toConversation { self.answer?(ask, target) }
    }

    func search() {
        if !showsDrawerColumn {
            if !isWide { toConversation() }
            slideDrawer(open: true)
        }
        isSearchAsked = true
    }

    func becomes(wide: Bool) {
        guard wide != isWide else { return }
        isWide = wide
        isDrawerOpen = false
        drawerDrag = 0
        turns = true
        settle()
    }

    func settle() {
        guard move == .none else { return }
        hosts.removeAll { $0.presentingViewController == nil }
        let wanted = isWide ? [] : opened
        let stands = zip(hosts, wanted).prefix { $0.thing.id == $1.id }.count
        if hosts.count > stands {
            takeDown(from: stands)
        } else if wanted.count > stands {
            put(wanted[stands], isLast: wanted.count == stands + 1)
        } else {
            turns = false
            covering = hosts.last?.thing.id
            if let front, isWide || covering == front.id { tellArrived(front.id) }
            guard hosts.isEmpty else { return }
            let owed = onceBare
            onceBare = []
            for act in owed { act() }
        }
    }

    private func takeDown(from index: Int) {
        let leaving = hosts[index...].map { $0.thing.id }
        move = .ours
        hosts[index].presentingViewController?.dismiss(animated: !turns) { [weak self] in
            guard let self else { return }
            hosts.removeAll { leaving.contains($0.thing.id) }
            movedOn()
        }
    }

    private func put(_ thing: PhoneThing, isLast: Bool) {
        guard let presenter = Self.presenter, presenter.view.window != nil else { return }
        let coordinator = presenter.transitionCoordinator ?? presenter.presentedViewController?.transitionCoordinator
        guard coordinator == nil, presenter.presentedViewController == nil else {
            move = .ours
            let waits = coordinator?.animate(alongsideTransition: { _ in }, completion: { [weak self] _ in self?.movedOn() }) ?? false
            if !waits { Task { movedOn() } }
            return
        }
        let host = PhoneThingHost(thing: thing, root: dress(AnyView(PhoneThingView(thing: thing).phoneFront(thing.id))))
        host.modalPresentationStyle = .fullScreen
        let source = grows?.thing == thing.id ? grows?.from : nil
        host.preferredTransition = .zoom { _ in source?.view }
        move = .ours
        hosts.append(host)
        presenter.present(host, animated: isLast && !turns) { [weak self] in self?.movedOn() }
        guard host.presentingViewController == nil else { return }
        hosts.removeAll { $0 === host }
        opened.removeAll { $0.id == thing.id }
        arrivals[thing.id] = nil
        move = .none
    }

    private func movedOn() {
        move = .none
        settle()
    }

    fileprivate func appeared(_ host: PhoneThingHost) {
        guard hosts.last === host else { return }
        if move == .theirs { move = .none }
        covering = host.thing.id
        tellArrived(host.thing.id)
        settle()
    }

    fileprivate func leaves() {
        if move == .none { move = .theirs }
    }

    fileprivate func left(_ host: PhoneThingHost) {
        guard move != .ours else { return }
        move = .none
        guard let index = hosts.firstIndex(where: { $0 === host }) else { return }
        let gone = Set(hosts[index...].map { $0.thing.id })
        hosts.removeSubrange(index...)
        opened.removeAll { gone.contains($0.id) }
        covering = hosts.last?.thing.id
        settle()
    }

    private func tellArrived(_ thing: UUID) {
        for told in arrivals.removeValue(forKey: thing) ?? [] { told() }
    }

    private static var presenter: UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var top = scene?.keyWindow?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}

final class PhoneThingHost: UIHostingController<AnyView> {
    let thing: PhoneThing

    init(thing: PhoneThing, root: AnyView) {
        self.thing = thing
        super.init(rootView: root)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("A thing is opened in code.") }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        PhoneRoom.shared.appeared(self)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isBeingDismissed { PhoneRoom.shared.leaves() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if presentingViewController == nil || isBeingDismissed { PhoneRoom.shared.left(self) }
    }
}
