// LoginView.swift

import Combine
import CoreImage.CIFilterBuiltins
import TDLibKit
import UIKit

// MARK: - LoginServerSwitch

/// The sign-in's Telegram server: production, or the test server debug builds can switch to.
struct LoginServerSwitch {
    let usesTestServer: () -> Bool
    /// Starts the sign-in again on the chosen server and returns the new sign-in's account ID.
    let select: (_ usesTestServer: Bool) throws -> UUID
}

// MARK: - LoginViewController

final class LoginViewController: UIViewController {
    // MARK: Private

    private static let qrCodeContext = CIContext()

    /// The national part of a +99966 number typed on the production server, and the test server sign-in that was
    /// started for it; the login screen of that sign-in submits it once phone entry is ready.
    private static var pendingTestServerNumber: (accountID: UUID, number: String)?

    private let authorization: LoginAuthorizationSession
    private let authorizationUpdates: AnyPublisher<TDLibAuthorizationState.Snapshot?, Never>
    private let hasOtherAccounts: () -> Bool
    private let otherAccountUserIDs: () -> [Int64]
    private let restartSignIn: (() throws -> Void)?
    private let serverSwitch: LoginServerSwitch?
    private var selectedCountry = PhoneNumberInfo(
        country: "RU",
        phoneNumberPrefix: "7",
        name: Locale(identifier: AppLocalization.shared.selectedLanguagePackID).localizedString(forRegionCode: "RU")
            ?? "Russia",
    )
    private var cancellables = Set<AnyCancellable>()
    private var renderedQRCodeLink: String?
    private var stageTimer: Timer?
    private var optionAction: LoginStageContent.Action?
    private var secondaryOptionAction: LoginStageContent.Action?

    private let formScrollView = UIScrollView()
    private let formContainer = UIView()
    private let formViewport = UILayoutGuide()
    private let continueStack = UIStackView()
    private var formTopInset: NSLayoutConstraint!
    private var lastFormViewportSize = CGSize.zero
    private var needsFieldReveal = false
    private let contentStack = UIStackView()
    private let titleLabel = UILabel()
    private let descriptionLabel = UILabel()
    private let qrCodeContainer = UIView()
    private let qrCodeView = UIImageView()
    private let countryButton = UIButton(type: .system)
    private let prefixLabel = UILabel()
    private let inputRow = UIStackView()
    private let inputField = UITextField()
    private let secondaryRow = UIStackView()
    private let secondaryField = UITextField()
    private let continueButton = UIButton(type: .system)
    private let optionButton = UIButton(type: .system)
    private let secondaryOptionButton = UIButton(type: .system)
    private let noteLabel = UILabel()
    private let navigationBar = TelegramClassicNavigationChrome()
    private let backButton = UIButton.telegramGlassIcon(UIImage(systemName: "chevron.backward"))
    private let accountsButton = UIButton(type: .system)
    private lazy var backItem = UIBarButtonItem(customView: backButton)
    private lazy var accountsItem = UIBarButtonItem(customView: accountsButton)
    private let serverLabel = UILabel()
    /// AuthorizationSequencePhoneEntryControllerNode's debugTapCounter: the last tap's time and the run of taps.
    private var debugTapCounter = (time: 0.0, count: 0)
    /// Set once a country is picked or the test server fixes the code, so a late detection doesn't replace it.
    private var countryIsChosen = false
    private var countryDetection: Task<Void, Never>?

    // MARK: Internal

    var isRevoked: Bool { authorization.isRevoked }

    convenience init(accountID: UUID?) {
        let authorization = LoginAuthorizationSession(
            accountID: accountID,
            currentSource: { TDLib.shared.activeAuthorizationSource },
            client: { TDLib.shared.authorizationClient(for: $0).map(LoginAuthorizationSession.Client.live) },
        )
        self.init(
            authorization: authorization, updates: TDLib.shared.authorizationUpdates,
            hasOtherAccounts: { TDLib.shared.accounts.contains { $0.id != accountID } },
            otherAccountUserIDs: { TDLib.shared.accounts.filter { $0.id != accountID }.compactMap(\.userID) },
            restartSignIn: accountID
                .map { accountID in { _ = try TDLib.shared.restartActiveSignIn(accountID: accountID) } },
            serverSwitch: accountID.map { accountID in
                LoginServerSwitch(
                    usesTestServer: { TDLib.shared.accounts.first { $0.id == accountID }?.usesTestServer == true },
                    select: { try TDLib.shared.restartActiveSignIn(accountID: accountID, usesTestServer: $0) },
                )
            },
        )
    }

    init(
        authorization: LoginAuthorizationSession,
        updates: AnyPublisher<TDLibAuthorizationState.Snapshot?, Never>,
        hasOtherAccounts: @escaping () -> Bool,
        otherAccountUserIDs: @escaping () -> [Int64] = { [] },
        restartSignIn: (() throws -> Void)? = nil,
        serverSwitch: LoginServerSwitch? = nil,
    ) {
        self.authorization = authorization
        self.authorizationUpdates = updates
        self.hasOtherAccounts = hasOtherAccounts
        self.otherAccountUserIDs = otherAccountUserIDs
        self.restartSignIn = restartSignIn
        self.serverSwitch = serverSwitch
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        stageTimer?.invalidate()
        countryDetection?.cancel()
    }

    override func willMove(toParent parent: UIViewController?) {
        if parent == nil {
            authorization.revoke()
            countryDetection?.cancel()
            stageTimer?.invalidate()
            stageTimer = nil
        }
        super.willMove(toParent: parent)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        if serverSwitch?.usesTestServer() == true {
            // Test server numbers are +99966 XYYYY, X being the data center; no country has that code.
            selectedCountry = PhoneNumberInfo(
                country: "",
                phoneNumberPrefix: "99966",
                name: L10n.betterTG("Accounts.TestServer"),
            )
            countryIsChosen = true
        }
        configureViews()
        configureConstraints()
        configurePublishers()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        navigationBar.topInset = view.safeAreaInsets.top
        navigationBar.applyIPhoneDuoLayout(
            view.iPhoneDuoLayout,
            windowControlsInset: view.windowControlsLeadingInset,
            host: view,
        )
        navigationBar.frame = CGRect(
            x: 0,
            y: 0,
            width: view.bounds.width,
            height: navigationBar.topInset + navigationBar.contentHeight,
        )
        navigationBar.setNeedsLayout()
        let topInset = view.safeAreaInsets.top + (navigationBar.isHidden ? 0 : navigationBar.contentHeight)
        formScrollView.verticalScrollIndicatorInsets.top = topInset
        if formTopInset.constant != topInset {
            formTopInset.constant = topInset
            needsFieldReveal = true
            view.setNeedsLayout()
            return
        }
        if lastFormViewportSize != formScrollView.bounds.size || needsFieldReveal {
            lastFormViewportSize = formScrollView.bounds.size
            needsFieldReveal = false
            revealFocusedField()
        }
    }

    private static func qrCodeImage(for link: String, side: CGFloat, scale: CGFloat) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(link.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage, output.extent.width > 0 else { return nil }
        // Whole-pixel modules keep the code sharp.
        let factor = max(1, floor(side * scale / output.extent.width))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: factor, y: factor))
        guard let image = qrCodeContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: image, scale: scale, orientation: .up)
    }

    private static func styleField(_ field: UITextField) {
        field.backgroundColor = .secondarySystemBackground
        field.textColor = .label
        field.tintColor = .systemBlue
        field.layer.cornerRadius = 10
        field.clearButtonMode = .whileEditing
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.autocorrectionType = .no
        field.heightAnchor.constraint(greaterThanOrEqualToConstant: 50).isActive = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    private static func styleRow(_ row: UIStackView) {
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        row.backgroundColor = .secondarySystemBackground
        row.layer.cornerRadius = 10
        row.layoutMargins = UIEdgeInsets(top: 0, left: 14, bottom: 0, right: 8)
        row.isLayoutMarginsRelativeArrangement = true
    }

    /// Sets the field's traits only when they change, so a timer render leaves the keyboard alone.
    private static func apply(
        _ content: LoginStageContent,
        to field: UITextField,
        placeholder: String,
        contentType: UITextContentType?,
    ) {
        if field.placeholder != placeholder { field.placeholder = placeholder }
        if field.keyboardType != content.keyboardType { field.keyboardType = content.keyboardType }
        if field.textContentType != contentType { field.textContentType = contentType }
        if field.autocapitalizationType != content.autocapitalization {
            field.autocapitalizationType = content.autocapitalization
        }
    }

    /// A text option; one without an action reads as a countdown.
    private static func apply(_ option: LoginStageContent.Option?, to button: UIButton, enabled: Bool) {
        button.isHidden = option == nil
        button.configuration?.title = option?.title
        button.configuration?.baseForegroundColor = option?.action == nil ? .secondaryLabel : nil
        button.isEnabled = enabled && option?.action != nil
    }

    private func revealFocusedField() {
        guard let field = [inputField, secondaryField].first(where: \.isFirstResponder) else { return }
        let rect = field.convert(field.bounds, to: formScrollView).insetBy(dx: 0, dy: -12)
        let current = formScrollView.contentOffset.y
        var offset = current
        if rect.maxY > current + formScrollView.bounds.height {
            offset = rect.maxY - formScrollView.bounds.height
        }
        // The scroll view extends under the bar; its visible editing area starts below the bar.
        if rect.minY < offset + formTopInset.constant {
            offset = rect.minY - formTopInset.constant
        }
        let maximum = max(0, formScrollView.contentSize.height - formScrollView.bounds.height)
        formScrollView.setContentOffset(CGPoint(x: 0, y: min(maximum, max(0, offset))), animated: false)
    }

    /// A number typed with its own "+" carries its country code, so the selected country's prefix steps aside.
    @objc private func inputChanged() {
        updatePrefixVisibility()
    }

    private func updatePrefixVisibility() {
        prefixLabel.isHidden = authorization.stage != .phoneNumber
            || (inputField.text ?? "").trimmingCharacters(in: .whitespaces).hasPrefix("+")
    }

    @objc private func fieldBeganEditing() {
        needsFieldReveal = true
        view.setNeedsLayout()
    }

    private func configureViews() {
        formScrollView.translatesAutoresizingMaskIntoConstraints = false
        formScrollView.contentInsetAdjustmentBehavior = .never
        formScrollView.keyboardDismissMode = .interactive
        formScrollView.alwaysBounceVertical = false
        view.addSubview(formScrollView)
        formContainer.translatesAutoresizingMaskIntoConstraints = false
        formScrollView.addSubview(formContainer)
        formContainer.addLayoutGuide(formViewport)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = 16
        contentStack.alignment = .fill
        formContainer.addSubview(contentStack)
        continueStack.axis = .vertical
        continueStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(continueStack)

        accountsButton.setTitle(L10n.betterTG("Accounts.Section"), for: .normal)
        accountsButton.titleLabel?.font = .systemFont(ofSize: 17, weight: .medium)
        accountsButton.tintColor = .label
        accountsButton.addTarget(self, action: #selector(showAccounts), for: .touchUpInside)
        backButton.accessibilityLabel = L10n.telegram("Common.Back")
        backButton.addTarget(self, action: #selector(backPressed), for: .touchUpInside)
        view.addSubview(navigationBar)

        serverLabel.text = L10n.betterTG("Accounts.TestServer")
        serverLabel.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .systemFont(
            ofSize: 13,
            weight: .semibold,
        ))
        serverLabel.adjustsFontForContentSizeCategory = true
        serverLabel.textAlignment = .center
        serverLabel.lineBreakMode = .byTruncatingTail
        serverLabel.textColor = .systemOrange

        // Telegram's sign-in opens its debug options after ten quick taps, release builds included; here a tap anywhere
        // off the controls counts, and the options switch the sign-in between the production and test servers. App
        // Review signs in on the test server this way.
        let debugTap = UITapGestureRecognizer(target: self, action: #selector(debugTapped))
        debugTap.cancelsTouchesInView = false
        debugTap.delegate = self
        view.addGestureRecognizer(debugTap)

        titleLabel.font = .preferredFont(forTextStyle: .largeTitle)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textAlignment = .center
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 0

        descriptionLabel.numberOfLines = 0

        // The code stays dark on white in both appearances so any camera reads it.
        qrCodeContainer.backgroundColor = .white
        qrCodeContainer.layer.cornerRadius = 16
        qrCodeView.translatesAutoresizingMaskIntoConstraints = false
        qrCodeView.contentMode = .scaleAspectFit
        qrCodeView.layer.magnificationFilter = .nearest
        qrCodeView.isAccessibilityElement = true
        qrCodeView.accessibilityTraits = .image
        qrCodeContainer.addSubview(qrCodeView)
        NSLayoutConstraint.activate([
            qrCodeView.widthAnchor.constraint(equalToConstant: 220),
            qrCodeView.heightAnchor.constraint(equalToConstant: 220),
            qrCodeView.topAnchor.constraint(equalTo: qrCodeContainer.topAnchor, constant: 16),
            qrCodeView.bottomAnchor.constraint(equalTo: qrCodeContainer.bottomAnchor, constant: -16),
            qrCodeView.centerXAnchor.constraint(equalTo: qrCodeContainer.centerXAnchor),
        ])

        var countryConfiguration = UIButton.Configuration.plain()
        countryConfiguration.titleAlignment = .leading
        countryConfiguration.image = UIImage(systemName: "chevron.down")
        countryConfiguration.imagePlacement = .trailing
        countryConfiguration.imagePadding = 8
        countryButton.configuration = countryConfiguration
        countryButton.contentHorizontalAlignment = .fill
        countryButton.addTarget(self, action: #selector(selectCountry), for: .touchUpInside)

        prefixLabel.textColor = .label
        prefixLabel.font = .preferredFont(forTextStyle: .body)
        prefixLabel.setContentHuggingPriority(.required, for: .horizontal)
        prefixLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        Self.styleField(inputField)
        inputField.addTarget(self, action: #selector(fieldBeganEditing), for: .editingDidBegin)
        inputField.addTarget(self, action: #selector(inputChanged), for: .editingChanged)
        Self.styleRow(inputRow)
        inputRow.addArrangedSubview(prefixLabel)
        inputRow.addArrangedSubview(inputField)

        Self.styleField(secondaryField)
        secondaryField.addTarget(self, action: #selector(fieldBeganEditing), for: .editingDidBegin)
        Self.styleRow(secondaryRow)
        secondaryRow.addArrangedSubview(secondaryField)

        var continueConfiguration = UIButton.Configuration.filled()
        continueConfiguration.title = L10n.telegram("Login.Continue")
        continueConfiguration.cornerStyle = .medium
        continueButton.configuration = continueConfiguration
        continueButton.addTarget(self, action: #selector(continueLogin), for: .touchUpInside)
        let continueHeight = continueButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 48)
        continueHeight.priority = .defaultHigh
        continueHeight.isActive = true

        var optionConfiguration = UIButton.Configuration.plain()
        optionConfiguration.titleAlignment = .center
        optionConfiguration.titleLineBreakMode = .byWordWrapping
        optionButton.configuration = optionConfiguration
        optionButton.addTarget(self, action: #selector(optionPressed), for: .touchUpInside)
        secondaryOptionButton.configuration = optionConfiguration
        secondaryOptionButton.addTarget(self, action: #selector(secondaryOptionPressed), for: .touchUpInside)

        noteLabel.numberOfLines = 0
        noteLabel.textAlignment = .center
        noteLabel.textColor = .secondaryLabel
        noteLabel.font = .preferredFont(forTextStyle: .subheadline)
        noteLabel.adjustsFontForContentSizeCategory = true

        contentStack.addArrangedSubview(titleLabel)
        contentStack.addArrangedSubview(descriptionLabel)
        contentStack.addArrangedSubview(qrCodeContainer)
        contentStack.addArrangedSubview(countryButton)
        contentStack.addArrangedSubview(inputRow)
        contentStack.addArrangedSubview(secondaryRow)
        continueStack.addArrangedSubview(continueButton)
        contentStack.addArrangedSubview(noteLabel)
        contentStack.addArrangedSubview(optionButton)
        contentStack.addArrangedSubview(secondaryOptionButton)
        render()
    }

    private func configureConstraints() {
        formTopInset = formViewport.topAnchor.constraint(equalTo: formContainer.topAnchor)
        let fitViewport = formContainer.heightAnchor.constraint(equalTo: formScrollView.frameLayoutGuide.heightAnchor)
        fitViewport.priority = .defaultLow
        let formWidth = contentStack.widthAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.widthAnchor,
            constant: -48,
        )
        formWidth.priority = .defaultHigh
        let buttonWidth = continueStack.widthAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.widthAnchor,
            constant: -48,
        )
        buttonWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            // Telegram anchors Continue 24 pt above the larger of the keyboard and bottom safe area.
            continueStack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -24),
            continueStack.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            continueStack.widthAnchor.constraint(
                lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor,
                constant: -48,
            ),
            continueStack.widthAnchor.constraint(lessThanOrEqualToConstant: 382),
            buttonWidth,
            formScrollView.topAnchor.constraint(equalTo: view.topAnchor),
            formScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            formScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            formScrollView.bottomAnchor.constraint(equalTo: continueStack.topAnchor),
            formContainer.topAnchor.constraint(equalTo: formScrollView.contentLayoutGuide.topAnchor),
            formContainer.bottomAnchor.constraint(equalTo: formScrollView.contentLayoutGuide.bottomAnchor),
            formContainer.leadingAnchor.constraint(equalTo: formScrollView.contentLayoutGuide.leadingAnchor),
            formContainer.trailingAnchor.constraint(equalTo: formScrollView.contentLayoutGuide.trailingAnchor),
            formContainer.widthAnchor.constraint(equalTo: formScrollView.frameLayoutGuide.widthAnchor),
            formContainer.heightAnchor.constraint(greaterThanOrEqualTo: formScrollView.frameLayoutGuide.heightAnchor),
            fitViewport,
            formTopInset,
            formViewport.bottomAnchor.constraint(equalTo: formContainer.bottomAnchor),
            contentStack.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            contentStack.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor, constant: -48),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 430),
            formWidth,
            // Centre when there is room; overflow scrolls without compressing fields or hiding secondary actions.
            contentStack.topAnchor.constraint(greaterThanOrEqualTo: formViewport.topAnchor, constant: 24),
            contentStack.bottomAnchor.constraint(lessThanOrEqualTo: formViewport.bottomAnchor, constant: -24),
            contentStack.centerYAnchor.constraint(equalTo: formViewport.centerYAnchor),
        ])
    }

    private func configurePublishers() {
        authorization.onChange = { [weak self] clearCredentials in
            guard let self else { return }
            if clearCredentials {
                inputField.text = nil
                inputField.placeholder = nil
                secondaryField.text = nil
                // All presented sheets/callbacks belong to the old auth stage.
                presentedViewController?.dismiss(animated: false)
                formScrollView.setContentOffset(.zero, animated: false)
                needsFieldReveal = true
            }
            render()
            if clearCredentials, let stage = authorization.stage, stage != .qrCode, view.window != nil {
                inputField.becomeFirstResponder()
                inputField.reloadInputViews()
            }
        }
        authorization.onError = { [weak self] message in self?.showError(message) }
        // TDLib publishes synchronously on main; an extra queued hop could
        // replay an older same-client state after the current snapshot.
        authorizationUpdates
            .sink { [weak self] state in self?.authorization.accept(state) }
            .store(in: &cancellables)

        nc.publisher(for: .telegramAccountsChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.render() }
            .store(in: &cancellables)
    }

    private func render() {
        let stage = authorization.stage
        let current = authorization.capture() != nil
        let content = LoginStageContent.make(
            stage: stage,
            state: authorization.snapshot?.state,
            remaining: authorization.remainingSeconds(),
        )
        let enabled = current && stage != nil && !authorization.isBusy

        titleLabel.text = content.title
        descriptionLabel.attributedText = content.text.map {
            LoginStageContent.attributed($0, font: .preferredFont(forTextStyle: .body), color: .secondaryLabel)
        }
        descriptionLabel.textAlignment = stage == .qrCode ? .natural : .center
        descriptionLabel.isHidden = content.text == nil

        if case .authorizationStateWaitOtherDeviceConfirmation(let value) = authorization.snapshot?.state {
            updateQRCode(link: value.link)
        } else {
            updateQRCode(link: nil)
        }
        qrCodeView.accessibilityLabel = content.title
        qrCodeContainer.isHidden = qrCodeView.image == nil

        countryButton.isHidden = stage != .phoneNumber
        countryButton.configuration?.title = selectedCountry.name
        updatePrefixVisibility()
        prefixLabel.text = "+\(selectedCountry.phoneNumberPrefix)"
        inputRow.isHidden = !content.acceptsInput
        Self.apply(content, to: inputField, placeholder: content.placeholder, contentType: content.contentType)
        inputField.isSecureTextEntry = content.isSecure
        secondaryRow.isHidden = content.secondaryPlaceholder == nil
        Self.apply(
            content,
            to: secondaryField,
            placeholder: content.secondaryPlaceholder ?? "",
            contentType: content.secondaryContentType,
        )
        inputField.isEnabled = enabled && content.acceptsInput
        secondaryField.isEnabled = inputField.isEnabled
        continueButton.isHidden = !content.acceptsInput
        continueButton.isEnabled = inputField.isEnabled
        countryButton.isEnabled = inputField.isEnabled

        optionAction = content.option?.action
        Self.apply(content.option, to: optionButton, enabled: enabled)
        secondaryOptionAction = content.secondaryOption?.action
        Self.apply(content.secondaryOption, to: secondaryOptionButton, enabled: enabled)
        noteLabel.text = content.note
        noteLabel.isHidden = content.note == nil

        backButton.isHidden = !authorization.canGoBack
        backButton.isEnabled = enabled
        backItem.isEnabled = enabled
        accountsButton.isEnabled = current
        accountsItem.isEnabled = current
        accountsButton.isHidden = !hasOtherAccounts()
        navigationItem.leftBarButtonItem = backButton.isHidden ? nil : backItem
        navigationItem.rightBarButtonItem = accountsButton.isHidden ? nil : accountsItem
        navigationItem.titleView = serverSwitch?.usesTestServer() == true ? serverLabel : nil
        navigationBar.configure(item: navigationItem, fallbackTitle: nil, showsBack: false, searchController: nil)
        navigationBar.isHidden = backButton.isHidden && accountsButton.isHidden && navigationItem.titleView == nil
        if !current || stage == nil || !content.acceptsInput {
            inputField.resignFirstResponder()
            secondaryField.resignFirstResponder()
        }
        updateStageTimer()
        if current, stage == .phoneNumber {
            detectCountry()
            if enabled, let pending = Self.pendingTestServerNumber, pending.accountID == authorization.accountID {
                Self.pendingTestServerNumber = nil
                let number = pending.number
                // Out of render: submitting reports busy through onChange, which renders again.
                DispatchQueue.main.async { [weak self] in
                    guard let self, authorization.stage == .phoneNumber else { return }
                    inputField.text = number
                    submitInput()
                }
            }
        }
    }

    /// Starts phone entry from the country Telegram places the connection in, as Telegram's phone entry starts from
    /// its default country, unless a country was already chosen or the number typed.
    private func detectCountry() {
        guard countryDetection == nil, !countryIsChosen, let token = authorization.capture(),
              let client = TDLib.shared.authorizationClient(for: token.source) else { return }
        countryDetection = Task { [weak self] in
            guard let country = await SelectCountryViewController.detectedCountry(client: client),
                  !Task.isCancelled, let self, authorization.permits(token), !countryIsChosen,
                  (inputField.text ?? "").isEmpty else { return }
            selectedCountry = country
            render()
        }
    }

    private func updateQRCode(link: String?) {
        guard link != renderedQRCodeLink else { return }
        renderedQRCodeLink = link
        qrCodeView.image = link.flatMap {
            Self.qrCodeImage(for: $0, side: 220, scale: max(1, traitCollection.displayScale))
        }
    }

    /// Renders every second while the step's server timer runs.
    private func updateStageTimer() {
        let isRunning = authorization.stageDeadline.map { $0 > Date() } == true
        if isRunning, stageTimer == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                self?.render()
            }
            stageTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        } else if !isRunning {
            stageTimer?.invalidate()
            stageTimer = nil
        }
    }

    @objc private func showAccounts() {
        guard let token = authorization.capture() else { return }
        let otherAccounts = TDLib.shared.sortedAccounts.filter { $0.id != authorization.accountID }
        guard !otherAccounts.isEmpty else { return }

        let alert = UIAlertController(
            title: L10n.betterTG("Accounts.Section"),
            message: nil,
            preferredStyle: .actionSheet,
        )
        for account in otherAccounts {
            alert.addAction(UIAlertAction(title: account.localizedTitle, style: .default) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, authorization.permits(token) else { return }
                    do {
                        try TDLib.shared.switchToAccount(account.id)
                    } catch {
                        if authorization.permits(token) { showError(error.localizedDescription) }
                    }
                }
            })
        }
        alert.addAction(UIAlertAction(title: L10n.telegram("Common.Cancel"), style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = accountsButton
            popover.sourceRect = accountsButton.bounds
        }
        present(alert, animated: true)
    }

    @objc private func selectCountry() {
        guard let token = authorization.capture(),
              let client = TDLib.shared.authorizationClient(for: token.source) else { return }
        let countries = SelectCountryViewController(
            selectedCountry: selectedCountry, client: client,
            contextIsCurrent: { [weak self] in self?.authorization.permits(token) == true },
        ) { [weak self] country in
            guard let self, authorization.permits(token) else { return }
            selectedCountry = country
            countryIsChosen = true
            render()
        }
        present(TelegramNavigationController(rootViewController: countries), animated: true)
    }

    @objc private func continueLogin() {
        // Telegram asks to accept blocking terms of service before signing up.
        if authorization.stage == .registration,
           case .authorizationStateWaitRegistration(let value) = authorization.snapshot?.state,
           value.termsOfService.showPopup,
           !(inputField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let token = authorization.capture()
        {
            presentTermsOfService(value.termsOfService, token: token, asksToAgree: true)
            return
        }
        submitInput()
    }

    private func submitInput() {
        if authorization.stage == .phoneNumber, startsTestServerSignIn(for: inputField.text ?? "") { return }
        authorization.submit(
            inputField.text ?? "",
            secondary: secondaryField.text ?? "",
            prefix: selectedCountry.phoneNumberPrefix,
        )
    }

    /// Test server numbers are +99966 XYYYY, X being the data center, and no country has that code: such a number typed
    /// on the production server starts the sign-in again on the test server, as the debug taps' Test Server does, and
    /// the new login screen sends it there.
    private func startsTestServerSignIn(for input: String) -> Bool {
        guard let serverSwitch, !serverSwitch.usesTestServer(), authorization.capture() != nil else { return false }
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = (trimmed.hasPrefix("+") ? trimmed : selectedCountry.phoneNumberPrefix + trimmed).filter(\.isNumber)
        guard digits.hasPrefix("99966") else { return false }
        do {
            let accountID = try serverSwitch.select(true)
            Self.pendingTestServerNumber = (accountID, String(digits.dropFirst(5)))
            logger.info("Login: restarted sign-in on the test server for a +99966 number")
        } catch {
            logger.error("Login: test server switch failed: \(error.localizedDescription, privacy: .public)")
            showError(error.localizedDescription)
        }
        return true
    }

    @objc private func optionPressed() {
        handle(optionAction)
    }

    @objc private func secondaryOptionPressed() {
        handle(secondaryOptionAction)
    }

    private func handle(_ action: LoginStageContent.Action?) {
        guard let action, let token = authorization.capture() else { return }
        switch action {
        case .requestQRCode:
            authorization.perform(.qrCode(otherUserIDs: otherAccountUserIDs()))
        case .resendCode:
            authorization.perform(.resendCode)
        case .openURL(let url):
            UIApplication.shared.open(url)
        case .forgotPassword:
            forgotPassword()
        case .resetEmail:
            confirmEmailReset(token: token)
        case .showTermsOfService:
            guard case .authorizationStateWaitRegistration(let value) = authorization.snapshot?.state else { return }
            presentTermsOfService(value.termsOfService, token: token, asksToAgree: false)
        case .usePhoneNumber:
            guard authorization.stage == .qrCode, let restartSignIn else { return }
            do {
                try restartSignIn()
            } catch {
                showError(error.localizedDescription)
            }
        }
    }

    /// Telegram's back button: a screen opened inside a step closes; a later step asks to stop its verification
    /// first and then returns to phone entry (`AuthorizationSequenceCodeEntryController`, sign-up and email).
    @objc private func backPressed() {
        guard let token = authorization.capture() else { return }
        if authorization.hasLocalStage {
            authorization.leaveLocalStage()
            return
        }
        let keys: (text: String, proceed: String, stop: String)? =
            switch authorization.stage {
            case .code:
                (
                    text: "Login.CancelPhoneVerification",
                    proceed: "Login.CancelPhoneVerificationContinue",
                    stop: "Login.CancelPhoneVerificationStop",
                )
            case .emailAddress,
                 .emailCode:
                (
                    text: "Login.CancelEmailVerification",
                    proceed: "Login.CancelEmailVerificationContinue",
                    stop: "Login.CancelEmailVerificationStop",
                )
            case .registration:
                (
                    text: "Login.CancelSignUpConfirmation",
                    proceed: "Login.CancelPhoneVerificationContinue",
                    stop: "Login.CancelPhoneVerificationStop",
                )
            default:
                nil
            }
        guard let keys else {
            authorization.changePhoneNumber()
            return
        }
        let alert = UIAlertController(title: nil, message: L10n.telegram(keys.text), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.telegram(keys.proceed), style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.telegram(keys.stop), style: .default) { [weak self] _ in
            guard let self, authorization.permits(token) else { return }
            authorization.changePhoneNumber()
        })
        present(alert, animated: true)
    }

    /// Telegram's "Forgot password?": a recovery email gets a code; without one only Telegram's explanation remains.
    private func forgotPassword() {
        guard case .authorizationStateWaitPassword(let value) = authorization.snapshot?.state else { return }
        guard value.hasRecoveryEmailAddress else {
            let alert = UIAlertController(
                title: nil,
                message: L10n.telegram("TwoStepAuth.RecoveryUnavailable"),
                preferredStyle: .alert,
            )
            alert.addAction(UIAlertAction(title: L10n.telegram("Common.OK"), style: .default))
            present(alert, animated: true)
            return
        }
        authorization.perform(.passwordRecovery)
    }

    /// Telegram's "Can't access this email?": a reset that needs waiting is confirmed first (`resetEmail`).
    private func confirmEmailReset(token: LoginAuthorizationSession.Token) {
        guard case .authorizationStateWaitEmailCode(let value) = authorization.snapshot?.state else { return }
        guard case .emailAddressResetStateAvailable(let available) = value.emailAddressResetState,
              available.waitPeriod > 0
        else {
            authorization.perform(.resetEmailAddress)
            return
        }
        let alert = UIAlertController(
            title: L10n.telegram("Login.Email.ResetTitle"),
            message: LoginStageContent.plain(
                "Login.Email.ResetText",
                value.codeInfo.emailAddressPattern,
                LoginStageContent.intervalText(seconds: available.waitPeriod),
            ),
            preferredStyle: .alert,
        )
        alert.addAction(UIAlertAction(title: L10n.telegram("Common.Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.telegram("Login.Email.Reset"), style: .default) { [weak self] _ in
            guard let self, authorization.permits(token) else { return }
            authorization.perform(.resetEmailAddress)
        })
        present(alert, animated: true)
    }

    /// Telegram's terms of service alert; when signing up it asks to agree (`AuthorizationSequenceController`).
    private func presentTermsOfService(
        _ terms: TDNativeTermsOfService,
        token: LoginAuthorizationSession.Token,
        asksToAgree: Bool,
    ) {
        let alert = UIAlertController(
            title: L10n.telegram("Login.TermsOfServiceHeader"),
            message: terms.text.text,
            preferredStyle: .alert,
        )
        if asksToAgree {
            let decline = L10n.telegram("Login.TermsOfServiceDecline")
            alert.addAction(UIAlertAction(title: decline, style: .cancel) { [weak self] _ in
                guard let self, authorization.permits(token) else { return }
                presentTermsDecline(terms, token: token)
            })
            let agree = L10n.telegram("Login.TermsOfServiceAgree")
            alert.addAction(UIAlertAction(title: agree, style: .default) { [weak self] _ in
                guard let self, authorization.permits(token) else { return }
                submitInput()
            })
        } else {
            alert.addAction(UIAlertAction(title: L10n.telegram("Common.OK"), style: .default))
        }
        present(alert, animated: true)
    }

    private func presentTermsDecline(_ terms: TDNativeTermsOfService, token: LoginAuthorizationSession.Token) {
        let alert = UIAlertController(
            title: L10n.telegram("Login.TermsOfServiceDecline"),
            message: L10n.telegram("Login.TermsOfServiceSignupDecline"),
            preferredStyle: .alert,
        )
        alert.addAction(UIAlertAction(title: L10n.telegram("Common.Cancel"), style: .cancel) { [weak self] _ in
            guard let self, authorization.permits(token) else { return }
            presentTermsOfService(terms, token: token, asksToAgree: true)
        })
        // Telegram ends the sign-up when its terms are declined.
        let decline = L10n.telegram("Login.TermsOfServiceDecline")
        alert.addAction(UIAlertAction(title: decline, style: .destructive) { [weak self] _ in
            guard let self, authorization.permits(token) else { return }
            authorization.changePhoneNumber()
        })
        present(alert, animated: true)
    }

    /// AuthorizationSequencePhoneEntryControllerNode's debugTap: ten taps, each within 0.4 s of the last.
    @objc private func debugTapped(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        let timestamp = CACurrentMediaTime()
        if debugTapCounter.time < timestamp - 0.4 {
            debugTapCounter = (timestamp, 0)
        }
        debugTapCounter = (timestamp, debugTapCounter.count + 1)
        guard debugTapCounter.count >= 10 else { return }
        debugTapCounter.count = 0
        presentServerSwitch()
    }

    /// DebugAccountsController's Production and Test choice for this sign-in; the current server is disabled.
    private func presentServerSwitch() {
        guard let serverSwitch, let token = authorization.capture() else { return }
        view.endEditing(true)
        let usesTestServer = serverSwitch.usesTestServer()
        let alert = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        for (title, testServer) in [
            (L10n.betterTG("Accounts.ProductionServer"), false),
            (L10n.betterTG("Accounts.TestServer"), true),
        ] {
            let action = UIAlertAction(title: title, style: .default) { [weak self] _ in
                guard let self else { return }
                guard authorization.permits(token) else {
                    logger.error("Login: server switch skipped, the sign-in step changed while the menu was open")
                    return
                }
                do {
                    _ = try serverSwitch.select(testServer)
                    logger
                        .info(
                            "Login: restarted sign-in on the \(testServer ? "test" : "production", privacy: .public) server",
                        )
                } catch {
                    logger.error("Login: server switch failed: \(error.localizedDescription, privacy: .public)")
                    showError(error.localizedDescription)
                }
            }
            action.isEnabled = testServer != usesTestServer
            alert.addAction(action)
        }
        alert.addAction(UIAlertAction(title: L10n.telegram("Common.Cancel"), style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
        }
        present(alert, animated: true)
    }

    private func showError(_ message: String) {
        let alert = UIAlertController(
            title: L10n.betterTG("Login.ErrorTitle"),
            message: message,
            preferredStyle: .alert,
        )
        alert.addAction(UIAlertAction(title: L10n.telegram("Common.OK"), style: .default))
        present(alert, animated: true)
    }
}

// MARK: UIGestureRecognizerDelegate

extension LoginViewController: UIGestureRecognizerDelegate {
    /// Taps on buttons and fields act on them and don't count toward the debug options.
    func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !(touch.view is UIControl)
    }
}
