// PeerProfileViewController.swift

import AVFoundation
import Combine
import TDLibKit
import UIKit

// MARK: - PeerProfileViewController

@MainActor final class PeerProfileViewController: UIViewController, UICollectionViewDelegate,
ClientRestorableNavigationEntry {
    /// Telegram's panes in its order (Members for a large group, `peerInfoAvailableMediaPanes`, Groups for a user,
    /// then a channel's Similar Channels or a bot's Similar Bots). A pane shows only when it has content.
    enum SharedTab: Int, CaseIterable {
        /// PeerInfoChatListPaneNode: Saved Messages' sublists, first on its profile.
        case savedChats = 13
        case members = 7
        /// PeerInfoStoryPaneNode: the stories saved to the profile, pinned ones first.
        case posts = 10
        /// PeerInfoGiftsPaneNode: the gifts kept on a user's or a channel's profile.
        case gifts = 12
        case media = 0
        case files = 1
        case audio = 2
        case voice = 3
        case links = 4
        case gifs = 5
        case groupsInCommon = 6
        case similarChannels = 8
        case similarBots = 9
        /// PeerInfoStoryPaneNode's archive scope on My Profile: the account's stories no longer shown to anyone.
        case archivedPosts = 11

        var title: String {
            switch self {
            case .savedChats: L10n.telegram("DialogList.TabTitle")
            case .posts: L10n.telegram("PeerInfo.PaneStories")
            case .archivedPosts: L10n.telegram("PeerInfo.PaneArchivedStories")
            case .gifts: L10n.telegram("PeerInfo.PaneGifts")
            case .media: L10n.telegram("PeerInfo.PaneMedia")
            case .files: L10n.telegram("PeerInfo.PaneFiles")
            case .audio: L10n.telegram("PeerInfo.PaneAudio")
            case .voice: L10n.telegram("PeerInfo.PaneVoiceAndVideo")
            case .links: L10n.telegram("PeerInfo.PaneLinks")
            case .gifs: L10n.telegram("PeerInfo.PaneGifs")
            case .groupsInCommon: L10n.telegram("PeerInfo.PaneGroups")
            case .members: L10n.telegram("PeerInfo.PaneMembers")
            case .similarChannels: L10n.telegram("PeerInfo.PaneRecommended")
            case .similarBots: L10n.telegram("PeerInfo.PaneRecommendedBots")
            }
        }

        var loadFailedText: String {
            switch self {
            case .archivedPosts,
                 .posts: L10n.betterTG("Profile.PostsLoadFailed")
            case .gifts: L10n.betterTG("Profile.GiftsLoadFailed")
            case .savedChats: L10n.betterTG("Profile.SavedChatsLoadFailed")
            case .media: L10n.betterTG("Profile.SharedMediaLoadFailed")
            case .files: L10n.betterTG("Profile.SharedFilesLoadFailed")
            case .audio: L10n.betterTG("Profile.SharedAudioLoadFailed")
            case .voice: L10n.betterTG("Profile.SharedVoiceLoadFailed")
            case .links: L10n.betterTG("Profile.SharedLinksLoadFailed")
            case .gifs: L10n.betterTG("Profile.SharedGIFsLoadFailed")
            case .groupsInCommon: L10n.betterTG("Profile.SharedGroupsLoadFailed")
            case .members: L10n.betterTG("Profile.SharedMembersLoadFailed")
            case .similarBots,
                 .similarChannels: L10n.betterTG("Profile.SimilarLoadFailed")
            }
        }

        var emptyText: String {
            switch self {
            case .archivedPosts,
                 .posts: L10n.betterTG("Profile.PostsEmpty")
            case .gifts: L10n.betterTG("Profile.GiftsEmpty")
            case .savedChats: L10n.betterTG("Profile.SavedChatsEmpty")
            case .media: L10n.betterTG("Profile.SharedMediaEmpty")
            case .files: L10n.betterTG("Profile.SharedFilesEmpty")
            case .audio: L10n.betterTG("Profile.SharedAudioEmpty")
            case .voice: L10n.betterTG("Profile.SharedVoiceEmpty")
            case .links: L10n.betterTG("Profile.SharedLinksEmpty")
            case .gifs: L10n.betterTG("Profile.SharedGIFsEmpty")
            case .groupsInCommon: L10n.betterTG("Profile.SharedGroupsEmpty")
            case .members: L10n.betterTG("Profile.NoMembers")
            case .similarBots,
                 .similarChannels: L10n.betterTG("Profile.SimilarEmpty")
            }
        }

        /// The message index a pane lists; Groups lists chats and Members lists people instead.
        var filter: SearchMessagesFilter? {
            switch self {
            case .media: .searchMessagesFilterPhotoAndVideo
            case .files: .searchMessagesFilterDocument
            case .audio: .searchMessagesFilterAudio
            case .voice: .searchMessagesFilterVoiceAndVideoNote
            case .links: .searchMessagesFilterUrl
            case .gifs: .searchMessagesFilterAnimation
            case .archivedPosts,
                 .gifts,
                 .groupsInCommon,
                 .members,
                 .posts,
                 .savedChats,
                 .similarBots,
                 .similarChannels: nil
            }
        }

        /// The panes of stories, which share their grid and their pages.
        var isStories: Bool {
            self == .posts || self == .archivedPosts
        }

        /// PeerInfoRecommendedPeersPane: the recommendations TDLib returns at once.
        var isSimilar: Bool {
            self == .similarChannels || self == .similarBots
        }

        /// Media and GIFs show a grid of previews; the other panes list their items.
        var isGrid: Bool {
            self == .media || self == .gifs
        }
    }

    private enum Section {
        case messages
    }

    private struct AvatarGalleryPayload {
        let extraPhotoCount: Int
        let historyRawOffset: Int
        let historyTotalCount: Int
        let items: [ProfileAvatarGalleryItem]
        let totalCount: Int
        let trailingPhotoID: Int64?
        let userID: Int64?
        /// A group or channel pages its photo history through its chat photo messages.
        var chatID: Int64?
        var nextMessageID: Int64 = 0

        var hasHistory: Bool {
            userID != nil || chatID != nil && nextMessageID != 0
        }
    }

    private struct UserPhotoRoleSignature: Equatable {
        let mainID: Int64?
        let personalID: Int64?
        let publicID: Int64?
    }

    /// PeerInfoVisualMediaPaneNode.contentType: Media lists photos and videos, or one kind of them.
    private enum MediaContentType {
        case photoOrVideo
        case photo
        case video
    }

    #if DEBUG
        /// `-ui-probe-main-web-app`: Open App shows on every other profile and opens the probe page after the terms.
        static var probeShowsOpenApp = false
        /// `-ui-probe-expanded-photo-paging`: the expanded photo lists the peer's photos three times over, so paging
        /// and
        /// its strip show on a profile with a single photo.
        static let probeRepeatsExpandedPhotos = ProcessInfo.processInfo.arguments.contains(
            "-ui-probe-expanded-photo-paging",
        )
        /// `-ui-probe-video-avatar PATH`: every photo of a profile plays the video at PATH as its animation, for a
        /// check where no reachable peer has a video photo.
        static let probeVideoAvatarPath: String? = {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-ui-probe-video-avatar") else { return nil }
            return arguments[safe: index + 1]
        }()
    #endif

    private static let giftCollectionsLimit = 6
    /// stargifts_pinned_to_top_limit's default.
    private static let giftPinLimit = 6

    private static let avatarExpandPullDistance: CGFloat = 80

    var onOpenMessage: ((Int64) -> Void)?
    var onPrepareGalleryReturn: ((Int64) async -> Bool)?
    var onGalleryReturnCompleted: ((Int64) -> Void)?
    var galleryReturnTarget: ((Int64) -> MediaGalleryTransitionTarget?)?
    var onSearch: (() -> Void)?
    /// Opened away from its own chat (forum Group Info, an avatar's Open Profile): the profile opens the chat itself
    /// and rebuilds itself after a same-account client renewal, since no chat below can host it.
    private(set) var opensChatItself = false

    /// The pane to open on once it turns up, as PeerInfoStoryGridScreen's saved or archive scope opens on its stories.
    var preferredSharedTab: SharedTab?

    private let accountID: UUID
    private let accountUserID: Int64?
    private let client: TDLibClient
    private let customChat: CustomChat
    /// The peer's profile colour (updateChatAccentColors), which colours the header as PeerInfoCoverComponent does.
    private var profileAccentColorID: Int
    private let profileCoverView = ProfileCoverView()
    /// PeerInfoHeaderNode's photo scale as the header collapses under the bar.
    private var headerCollapseScale: CGFloat = 1
    /// PeerInfoHeaderNode's expanded avatar: a pull past the threshold opens the photo across the width above the
    /// header, where the round photo had been; scrolling back into the list closes it.
    private let expandedAvatarView = ProfileAvatarView()
    /// Holds the expanded photo under its name and strip, so only the photo slides as it pages.
    private let expandedPhotoContainer = UIView()
    /// PeerInfoAvatarListItemNode's video: an animated photo plays muted and looping over its still.
    private let expandedVideoLayer = AVPlayerLayer()
    private var expandedVideoLooper: AVPlayerLooper?
    private var expandedVideoTask: Task<Void, Never>?
    /// PeerInfoAvatarTransformContainerNode's video: the round photo plays its animation muted and looping.
    private let headerVideoLayer = AVPlayerLayer()
    private var headerVideoLooper: AVPlayerLooper?
    private var headerVideoTask: Task<Void, Never>?
    private var headerVideoFileID: Int?
    /// The name and status over the expanded photo's bottom edge, on a darkening gradient.
    private let expandedNameView = ProfileExpandedNameView()
    /// PeerInfoAvatarListContainerNode's photos and its strip of segments, paged in place by tapping the sides.
    private let expandedPhotoIndicator = ProfilePhotoIndicatorView()
    private var expandedPhotos = [ProfileAvatarGalleryItem]()
    private lazy var expandedPhotoIndicatorTop = expandedPhotoIndicator.topAnchor.constraint(
        equalTo: expandedPhotoContainer.topAnchor,
        constant: 8,
    )
    private var expandedPhotoIndex = 0
    private var expandedPhotosTask: Task<Void, Never>?
    private var isAvatarExpanded = false
    private var avatarSizeConstraints = [NSLayoutConstraint]()
    /// The cover's colour over the bar, above the list, while the cover is at the list's top edge.
    private let profileCoverTopFill = UIView()
    private let isSelfProfile: Bool
    /// PeerInfoScreen's `isMyProfile`: the account's own profile from Settings' My Profile, under the account's name
    /// and online, with no action buttons. The account's chat with itself is Saved Messages otherwise.
    private let isMyProfile: Bool

    private let topic: MessageTopic?
    private let restoration: PeerProfileRestorationState?
    private var restoredViewport: PeerProfileViewport?
    private var restoredSnapshotApplied = false
    private var restorationIdentity: PeerProfileRestorationIdentity
    private let metadataPreparation = PeerProfileMetadataPreparation()
    private var preparedMetadata: (TdUpdateSource, CustomChat)?
    private var clientOwnerRetired = false
    private let editorRetention = PeerProfileEditorRetention()
    private weak var membersChild: PeerProfileMembersViewController?
    private var infoPermission: PeerProfileInfoPermissionState
    private var currentChatTitle: String
    private var currentChatPhotoInfo: ChatPhotoInfo?
    private var currentUserProfilePhoto: ProfilePhoto?
    private var currentUserPhotoRoleSignature: UserPhotoRoleSignature?
    private var currentStatusText: String
    /// `updateChatOnlineMemberCount` for a group, which adds ", M online" to its member count.
    private var onlineMemberCount = 0
    private var currentStatusIsOnline = false
    private var currentBioText = ""
    private var currentDetailTexts = [String]()
    private let avatarView = ProfileAvatarView()
    /// Telegram's story ring around the profile photo (PeerInfoAvatarTransformContainerNode: 3 pt, 1.5 pt once seen).
    private let storyRingView = StoryAvatarRingView(activeLineWidth: 3, inactiveLineWidth: 1.5)
    private lazy var avatarTapGesture = UITapGestureRecognizer(target: self, action: #selector(avatarPressed))
    private let titleLabel = UILabel()
    /// PeerInfoHeaderNode's title line: the name, the emoji status (or Premium star) 4 pt after it and the credibility
    /// badge 4 pt after that, centred together.
    private let titleRow = UIStackView()
    private let titleStatusView = PeerEmojiStatusView(side: 26, loopLimit: nil)
    private let titleBadgeView = UIImageView()
    private let statusLabel = UILabel()
    private let bioLabel = UILabel()
    private let personalChannelView = PersonalChannelCardView()
    /// PeerInfoProfileItems' `.unofficial` section, first under the buttons.
    private let unofficialWarningView = ProfileWarningCardView()
    private let infoCardView = ProfileInfoCardView()
    /// A small group's members under its info (PeerInfoMembersData.shortList), where a larger one gets the pane.
    private let shortMembersView = ProfileShortMembersView()
    /// The community the chat or bot belongs to (PeerInfoScreenCommunityItem).
    private let communityView = ProfileCommunityView()
    private var communityID: Int64 = 0
    private var communityTask: Task<Void, Never>?
    /// PeerInfoScreenCommentItem under the info block, as Bot.AddToChatInfo.
    private let infoFooterLabel = UILabel()
    private let musicStripView = ProfileMusicStripView()
    private var isOpeningMusic = false
    private var businessLocation: TDNativeBusinessLocation?
    private var infoBirthdate: TDNativeBirthdate?
    private var lastUserFullInfo: UserFullInfo?
    private var addedToContacts = false
    /// What Block or Unblock set, until full info catches up.
    private var blockedOverride: Bool?
    /// The secret chat's keyHash once it's ready, for Encryption Key.
    private var secretKeyHash: Data?
    private var secretKeyTask: Task<Void, Never>?
    private var topicLinkTask: Task<Void, Never>?
    private var personalChannelID: Int64 = 0
    private var personalChannelTask: Task<Void, Never>?
    private let detailsLabel = UILabel()
    private let actionStack = UIStackView()
    private lazy var messageActionButton = profileButton(
        title: L10n.telegram("PeerInfo.ButtonMessage"),
        symbol: "message.fill",
        action: #selector(messagePressed),
    )
    private lazy var searchActionButton = profileButton(
        title: L10n.telegram("PeerInfo.ButtonSearch"),
        symbol: "magnifyingglass",
        action: #selector(searchPressed),
    )
    private lazy var membersActionButton = profileButton(
        title: L10n.telegram("Group.Info.Members"),
        symbol: "person.2.fill",
        action: #selector(membersPressed),
    )
    private lazy var administratorsActionButton = profileButton(
        title: L10n.telegram("Channel.Info.Management"),
        symbol: "person.badge.key.fill",
        action: #selector(administratorsPressed),
    )
    private lazy var moreActionButton = profileButton(
        title: L10n.telegram("PeerInfo.ButtonMore"),
        symbol: "ellipsis",
        action: #selector(morePressed),
    )
    /// PeerInfoProfileItems' Open App under a bot's about text (`botInfo.flags.contains(.hasWebApp)`), a 52 pt filled
    /// button. Fake and scam bots get their warning in its place.
    private lazy var openAppButton: UIButton = {
        var configuration = UIButton.Configuration.filled()
        configuration.title = L10n.telegram("PeerInfo.OpenAppButton")
        configuration.cornerStyle = .large
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .systemFont(ofSize: 17, weight: .semibold)
            return outgoing
        }
        let button = UIButton(configuration: configuration)
        button.addTarget(self, action: #selector(openAppPressed), for: .touchUpInside)
        button.isHidden = true
        return button
    }()

    private lazy var webAppLauncher = WebAppLauncher(host: .init(
        accountID: accountID,
        client: client,
        presenter: { [weak self] in self },
        isCurrent: { [weak self] in self?.contextIsCurrent == true },
        actions: .init(
            openTelegramLink: { [weak self] url in TelegramLinkRouter.shared.open(url, from: self) },
            switchInline: { _, _ in },
        ),
    ))
    private var moreMenuTask: Task<Void, Never>?
    private let profileHeaderView = UIView()
    private let sharedTabs = FolderPickerView()
    private var selectedSharedTab = SharedTab.media
    /// The user picked a pane; until then a first pane that turns up later, such as Saved Messages' Chats once
    /// TDLib sends its sublists, takes the selection.
    private var sharedTabChosenByUser = false
    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
    /// SparseItemGrid's zoom level: the photos and videos to a row, 3 at first, pinched between 2 and 12.
    private var mediaColumns: Int = {
        #if DEBUG
            // `-debug-media-columns N`: the grid's first zoom level, to check it without a pinch.
            let arguments = ProcessInfo.processInfo.arguments
            if let index = arguments.firstIndex(of: "-debug-media-columns"), index + 1 < arguments.count,
               let columns = Int(arguments[index + 1]), (2...12).contains(columns)
            {
                return columns
            }
        #endif
        return 3
    }() {
        didSet { mediaColumnsSubject.send(mediaColumns) }
    }

    private lazy var mediaColumnsSubject = CurrentValueSubject<Int, Never>(mediaColumns)

    private var mediaContentType = MediaContentType.photoOrVideo
    private var mediaOptionsTask: Task<Void, Never>?
    private var mediaJumpTask: Task<Void, Never>?
    private lazy var savedMessagesModeItem: UIBarButtonItem = {
        let item = UIBarButtonItem(primaryAction: UIAction(
            image: UIImage(systemName: "ellipsis"),
        ) { [weak self] _ in self?.openSavedMessagesModeMenu() })
        item.accessibilityLabel = L10n.telegram("Common.More")
        return item
    }()

    private lazy var mediaOptionsItem: UIBarButtonItem = {
        let item = UIBarButtonItem(primaryAction: UIAction(
            image: UIImage(systemName: "ellipsis"),
        ) { [weak self] _ in self?.openMediaOptionsMenu() })
        item.accessibilityLabel = L10n.telegram("Common.More")
        return item
    }()

    private var dataSource: UICollectionViewDiffableDataSource<Section, Int64>!
    private var messagesByID = [Int64: Message]()
    /// SparseItemGridScrollingArea over the Media tab's grid.
    private let scrollingArea = SparseScrollingAreaView()
    private var cancellables = Set<AnyCancellable>()
    private var infoTask: Task<Void, Never>?
    private var avatarHistoryTask: Task<Void, Never>?
    private var avatarHistoryRequestID: UUID?
    private var avatarReconciliationTask: Task<Void, Never>?
    private var avatarReconciliationRequestID: UUID?
    private var chatMetadataTask: Task<Void, Never>?
    private var permissionTask: Task<Void, Never>?
    private var historyTask: Task<Void, Never>?
    private var historyRequest = PeerProfileHistoryRequest()
    private var sharedMessageRefresh: PeerProfileSharedMessageRefresh?
    private var sharedSnapshotScheduled = false
    private var sharedViewportGeneration = UInt64.zero
    private var sharedCellReadiness = [Int64: Bool]()
    /// What a shared cell shows. A snapshot reconfigures only cells whose signature changed, so a page load or a
    /// refresh of other items does not restart every thumbnail.
    private var sharedCellSignatures = [Int64: SharedCellSignature]()
    private var oldestMessageID: Int64?
    private var hasMore = true
    private var historyError: String?
    private var sharedTotalMessageCount: Int?
    private var currentProfilePhoto: ChatPhoto?
    private var currentBasicGroupMembers = [ChatMember]()
    private var currentSupergroupCanGetMembers = false
    /// supergroupFullInfo.canGetStatistics: the More menu's Statistics (cachedData's canViewStats).
    private var currentCanGetStatistics = false
    private var avatarHistoryRawOffset = 0
    private var avatarHistoryTotalCount = 0
    private var avatarHistoryExtraPhotoCount = 0
    private var avatarHistoryKnownPhotoIDs = Set<Int64>()
    private var avatarHistoryTrailingPhotoID: Int64?
    private var avatarHistoryUserID: Int64?
    private var avatarHistoryChatID: Int64?
    private var avatarHistoryNextMessageID = Int64.zero
    /// The open avatar gallery has its full list, not only the photo it opened on.
    private var avatarGalleryListLoaded = false
    private var metadataGeneration = UInt64.zero
    private var fullInfoGeneration = UInt64.zero
    private var avatarMetadataGeneration = UInt64.zero
    private var hasHydratedFullInfo = false
    private var metadataRenderScheduled = false
    private var renderedAvatarFileID: Int?
    private var renderedAvatarItemID: Int64?
    private weak var activeMediaGallery: MediaGalleryViewController?
    /// The Files or Audio row whose file is downloading to open or play, as Telegram's list pane downloads in place.
    private var sharedItemDownload: (messageID: Int64, fileID: Int, task: Task<Void, Never>, updates: AnyCancellable?)?
    private var sharedItemProgress = [Int64: Float]()
    /// Panes with content, nil until the first counts arrive. A pane whose count is unknown stays until it is known.
    private var availableSharedTabs: [SharedTab]?
    private var sharedTabCounts = [SharedTab: Int]()
    private var sharedTabCountsLoaded = false
    private var sharedTabCountTask: Task<Void, Never>?
    private var sharedTabsHeightConstraint: NSLayoutConstraint!
    private var groupsInCommonCount: Int?
    /// The stories saved to the profile: their identifiers in Telegram's order, pinned ones first.
    private var posts = [Int64]()
    private var postsByID = [Int64: Story]()
    private var pinnedPostIDs = Set<Int>()
    private var postsCount: Int?
    private var archivedPostsCount: Int?
    private var postsCountTask: Task<Void, Never>?
    private var postsTask: Task<Void, Never>?
    private var postsHasMore = true
    private var postsGeneration = UInt64.zero
    /// The profile's story albums (getChatStoryAlbums) and the one the Posts grid shows, nil for All Stories.
    private var storyAlbums = [(id: Int, name: String)]()
    private var selectedAlbumID: Int?
    /// PeerInfoScreen's selectedMessageIds: the shared messages picked while a message pane selects; nil otherwise.
    private var selectedMessageIDs: Set<Int64>?
    private var messageSelectionToolbar: StickerSelectionToolbar?
    /// PeerInfoStoryPaneNode's selectedIds: the stories picked while the grid selects; nil otherwise.
    private var selectedPostIDs: Set<Int64>?
    private var postSelectionToolbar: StickerSelectionToolbar?
    /// PeerInfoStoryPaneNode's reordering: pinned stories in All Stories, or an album's stories, follow the finger.
    private var isReorderingPosts = false
    /// The album tabs moved during this reordering; Done saves them with reorderStoryAlbums.
    private var albumOrderChanged = false
    /// A tile moved during this reordering; only then does Done save the stories' order.
    private var postOrderChanged = false
    /// GiftsListView's reordering: the collection tabs and the movable gifts follow the finger; Done saves.
    private var isReorderingGifts = false
    private var giftOrderChanged = false
    private var giftCollectionOrderChanged = false
    private lazy var reorderGesture: UILongPressGestureRecognizer = {
        let gesture = UILongPressGestureRecognizer(target: self, action: #selector(reorderPanned(_:)))
        gesture.minimumPressDuration = 0.15
        gesture.isEnabled = false
        return gesture
    }()

    /// BottomButtonPanelComponent's Add Stories under an album the account manages.
    private var albumAddButton: UIButton?
    /// Telegram's Members pane (PeerInfoData's long list), made once the group qualifies.
    private var membersPane: PeerProfileMembersPane?
    private var savedChatsPane: PeerProfileSavedChatsPane?
    private var giftsPane: PeerProfileGiftsPane?
    private var canEditProfile = false
    private lazy var giftsFilterItem: UIBarButtonItem = {
        let item = UIBarButtonItem(primaryAction: UIAction(
            image: UIImage(systemName: "line.3.horizontal.decrease"),
        ) { [weak self] _ in self?.openGiftsFilterMenu() })
        item.accessibilityLabel = L10n.betterTG("Profile.GiftsFilter")
        return item
    }()

    /// The full info's gift count; the panes wait for it, since Gifts comes second.
    private var giftCount: Int?
    private var currentSupergroupMemberCount = 0
    /// The group's full info arrived (or failed): the Members pane's place is known.
    private var membersInfoLoaded = false
    private var groupsInCommon = [Int64]()
    private var groupsByID = [Int64: CustomChat]()
    private var groupsInCommonOffset = Int64.zero
    private var groupsInCommonHasMore = true
    private var groupsInCommonTask: Task<Void, Never>?
    private var groupsInCommonGeneration = UInt64.zero
    /// getChatSimilarChatCount or getBotSimilarBotCount; the pane shows once it is above zero.
    private var similarCount: Int?
    private var similarCountTask: Task<Void, Never>?
    private var similarChats = [Int64]()
    private var similarByID = [Int64: CustomChat]()
    private var similarTask: Task<Void, Never>?
    private var similarGeneration = UInt64.zero
    private var similarLoaded = false
    private weak var activeAvatarGallery: ProfileAvatarGalleryViewController?
    private lazy var mediaPlaybackContext = MediaGalleryPlaybackContext(
        client: client,
        location: ChatLocation(accountID: accountID, chatID: customChat.id, clientID: client.id, topic: topic),
        tdlib: .shared,
    )
    private lazy var mediaRevealSession = mediaPlaybackContext.map(MediaRevealSession.init)

    var navigationClientSource: TdUpdateSource? { restorationIdentity.origin }

    /// The current pane's message filter: Media's narrows to photos or videos when only one kind shows.
    private var effectiveSharedFilter: SearchMessagesFilter? {
        guard currentSharedTab == .media else { return currentSharedTab.filter }
        return switch mediaContentType {
        case .photoOrVideo: .searchMessagesFilterPhotoAndVideo
        case .photo: .searchMessagesFilterPhoto
        case .video: .searchMessagesFilterVideo
        }
    }

    /// The account's own chat shown as Saved Messages, as it is when opened from that chat.
    private var isSavedMessagesProfile: Bool {
        isSelfProfile && !isMyProfile
    }

    /// PeerInfoData's hasSavedMessagesChats: Saved Messages lists its sublists while some come from another chat, or
    /// while it is viewed as chats.
    private var showsSavedChats: Bool {
        guard isSavedMessagesProfile, topic == nil, let savedChatsPane, savedChatsPane.hasLoaded else { return false }
        return SavedMessagesViewMode.viewsAsChats(accountID: accountID)
            || savedChatsPane.items.contains { $0 != savedChatsPane.myNotesItem }
    }

    private var currentSharedTab: SharedTab {
        selectedSharedTab
    }

    private var displayedAvatarFile: File? {
        currentUserProfilePhoto?.big ?? currentProfilePhotoSize?.photo ?? currentChatPhotoInfo?.big
    }

    private var displayedAvatarMinithumbnail: Minithumbnail? {
        currentUserProfilePhoto?.minithumbnail
            ?? currentProfilePhoto?.minithumbnail
            ?? currentChatPhotoInfo?.minithumbnail
    }

    private var avatarGalleryIsAvailable: Bool {
        currentUserProfilePhoto.map { $0.id != 0 } == true
            || currentProfilePhoto != nil
            || !isSelfProfile && currentChatPhotoInfo != nil
    }

    private var avatarGalleryFallbackItem: ProfileAvatarGalleryItem? {
        if let currentUserProfilePhoto,
           let item = ProfileAvatarGalleryItem(profilePhoto: currentUserProfilePhoto)
        {
            return item
        }
        if let currentProfilePhoto {
            return ProfileAvatarGalleryItem(photo: currentProfilePhoto)
        }
        guard !isSelfProfile else { return nil }
        return ProfileAvatarGalleryItem(current: currentChatPhotoInfo)
    }

    private var currentProfilePhotoSize: PhotoSize? {
        currentProfilePhoto?.sizes.max { lhs, rhs in
            let lhsPixels = Int64(lhs.width) * Int64(lhs.height)
            let rhsPixels = Int64(rhs.width) * Int64(rhs.height)
            if lhsPixels == rhsPixels {
                return max(lhs.photo.size, lhs.photo.expectedSize) < max(rhs.photo.size, rhs.photo.expectedSize)
            }
            return lhsPixels < rhsPixels
        }
    }

    private var displayedAvatarItemID: Int64? {
        if let currentUserProfilePhoto, currentUserProfilePhoto.id != 0 {
            return currentUserProfilePhoto.id
        }
        if let currentProfilePhoto {
            return currentProfilePhoto.id
        }
        guard !isSelfProfile, let currentChatPhotoInfo else { return nil }
        return -Int64(currentChatPhotoInfo.big.id) - 1
    }

    private var contextIsCurrent: Bool {
        !clientOwnerRetired && !restorationIdentity.revoked
            && TDLib.shared.activeAccountID == accountID && TDLib.shared.activeClient.id == client.id
    }

    private var sortedSharedMessages: [Message] {
        messagesByID.values.sorted {
            $0.date == $1.date ? $0.id > $1.id : $0.date > $1.date
        }
    }

    private var canWaitForClientRestoration: Bool {
        !clientOwnerRetired && !restorationIdentity.revoked && accountUserID != nil
            && TDLib.shared.activeAccountID == accountID && TDLib.shared.activeAccount?.userID == accountUserID
            && chatListActionOwnerIsAttached
            && (navigationController?.topViewController === self || membersChild?.canRetain(
                parent: self, accountID: accountID, actorID: accountUserID, chatID: customChat.id,
            ) == true)
            && presentedViewController == nil && activeMediaGallery == nil && activeAvatarGallery == nil
            && !isPresentingTelegramContextMenu
    }

    /// A same-account client renewal (the app returning from the background) keeps an open shared-media or avatar
    /// gallery, as it keeps the chat's: the gallery moves its items to the renewed client, and this profile is
    /// replaced once the gallery closes.
    private var keepsGalleryThroughClientRenewal: Bool {
        (activeMediaGallery != nil || activeAvatarGallery != nil) && !clientOwnerRetired && !restorationIdentity
            .revoked && accountUserID != nil
            && TDLib.shared.activeAccountID == accountID && TDLib.shared.activeAccount?.userID == accountUserID
    }

    /// The open avatar gallery's client while it belongs to this account: the profile's own client, or the renewed
    /// client the gallery moved its photos to.
    private var avatarGalleryClient: TDLibClient? {
        guard let activeAvatarGallery,
              !clientOwnerRetired,
              !restorationIdentity.revoked,
              TDLib.shared.activeAccountID == accountID,
              TDLib.shared.activeClient.id == activeAvatarGallery.client.id
        else { return nil }
        return activeAvatarGallery.client
    }

    /// The screen under this profile already shows its chat (a forum's topic list for Group Info).
    private var chatIsBelow: Bool {
        guard let stack = navigationController?.viewControllers,
              let index = stack.firstIndex(where: { $0 === self }), index > 0 else { return false }
        let below = stack[index - 1]
        return (below as? ChatViewController)?.displayedChatID == customChat.id
            || (below as? ForumTopicsViewController)?.displayedChatID == customChat.id
    }

    /// The peer's active stories ring the avatar, which then opens them, as Telegram's profile does
    /// (requestAvatarExpansion opens expiring stories before the photo gallery).
    private var storyRingStyle: StoryAvatarRingView.Style? {
        isSelfProfile ? nil : customChat.activeStoryState?.ringStyle
    }

    /// The owner or an administrator of this group or channel, who reaches Telegram's management screens.
    private var isChatAdministrator: Bool {
        let status: ChatMemberStatus? =
            switch customChat.type {
            case .group(let group): group.status
            case .supergroup(let group): group.status
            case .bot,
                 .user: nil
            }
        return switch status {
        case .chatMemberStatusAdministrator?: true
        case .chatMemberStatusCreator(let creator)?: creator.isMember
        default: false
        }
    }

    /// The chats with a Members pane: groups, outside a topic (PeerInfoData reads members for a peer location only).
    private var listsMembers: Bool {
        guard topic == nil else { return false }
        return switch customChat.type {
        case .group: true
        case .supergroup(let group): !group.isChannel
        case .bot,
             .user: false
        }
    }

    /// PeerInfoData's long list: a group whose members the account may read, with more than five of them.
    private var showsMembersPane: Bool {
        guard listsMembers else { return false }
        return switch customChat.type {
        case .group(let group):
            max(group.memberCount, currentBasicGroupMembers.count) > PeerProfileMembersPane.threshold
        case .supergroup(let group):
            currentSupergroupCanGetMembers
                && max(group.memberCount, currentSupergroupMemberCount) > PeerProfileMembersPane.threshold
        case .bot,
             .user:
            false
        }
    }

    /// A channel's recommendations, outside its topics.
    private var listsSimilarChannels: Bool {
        topic == nil && customChat.supergroup?.isChannel == true
    }

    /// PeerInfoData's group status: the member count, then ", M online" once more than one member is online.
    private var displayedStatusText: String {
        guard topic == nil, onlineMemberCount > 1 else { return currentStatusText }
        let memberCount: Int =
            switch customChat.type {
            case .group(let group): group.memberCount
            case .supergroup(let group) where !group.isChannel:
                currentSupergroupMemberCount > 0 ? currentSupergroupMemberCount : group.memberCount
            default: 0
            }
        guard memberCount > 0 else { return currentStatusText }
        return ChatVM.memberStatus(memberCount: memberCount, onlineMemberCount: onlineMemberCount)
    }

    /// PeerInfoData's story pane: a user's or a channel's stories saved to the profile, the account's own on My
    /// Profile. Saved Messages, bots and basic groups have none.
    private var listsPosts: Bool {
        if isSavedMessagesProfile || customChat.bot != nil { return false }
        switch customChat.type {
        case .supergroup,
             .user: return true
        case .bot,
             .group: return false
        }
    }

    /// PeerInfoData's gifts pane: a user's (My Profile's too) or a channel's gifts, never Saved Messages' or a topic's.
    private var listsGifts: Bool {
        if isSavedMessagesProfile || topic != nil { return false }
        switch customChat.type {
        case .bot,
             .supergroup,
             .user: return true
        case .group: return false
        }
    }

    /// The folder tab shows over Posts once the profile has albums.
    private var showsAlbumTabs: Bool {
        currentSharedTab == .posts && (!storyAlbums.isEmpty || managesStories)
    }

    /// PeerInfoStoryPaneNode.canManageStories, as BetterTG reads it: the account's own profile.
    private var managesStories: Bool {
        isMyProfile
    }

    private var albumTabsView: StoryAlbumTabsView? {
        collectionView.visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionHeader)
            .first as? StoryAlbumTabsView
    }

    /// PeerInfoProfileItems' warning in place of the about text for an account, bot, group or channel reported as fake
    /// or as a scam.
    private var verificationWarning: String? {
        #if DEBUG
            // `-ui-probe-scam-warning`: My Profile reads as a user reported as a scam.
            if isSelfProfile, ProcessInfo.processInfo.arguments.contains("-ui-probe-scam-warning") {
                return L10n.telegram("UserInfo.ScamUserWarning")
            }
        #endif
        let status: VerificationStatus?
        let key: String
        switch customChat.type {
        case .user(let user):
            status = user.verificationStatus
            key = "User"
        case .bot(let user):
            status = user.verificationStatus
            key = "Bot"
        case .supergroup(let group):
            status = group.verificationStatus
            key = group.isChannel ? "Channel" : "Group"
        case .group:
            return nil
        }
        guard let status, status.isFake || status.isScam else { return nil }
        let kind = status.isFake ? "Fake" : "Scam"
        let prefix = key == "User" || key == "Bot" ? "UserInfo" : key == "Channel" ? "ChannelInfo" : "GroupInfo"
        return L10n.telegram("\(prefix).\(kind)\(key)Warning")
    }

    init(
        customChat: CustomChat, topic: MessageTopic?, client: TDLibClient, accountID: UUID,
        restoration: PeerProfileRestorationState? = nil,
        isMyProfile: Bool = false,
    ) {
        self.customChat = customChat
        self.profileAccentColorID = customChat.chat.profileAccentColorId
        self.topic = topic
        self.client = client
        self.accountID = accountID
        self.infoPermission = PeerProfileInfoPermissionState(
            source: TdUpdateSource(accountID: accountID, clientID: client.id),
            chatID: customChat.id, chatType: customChat.chat.type, permissions: customChat.chat.permissions,
            status: customChat.group?.status ?? customChat.supergroup?.status,
        )
        let accountUserID = TDLib.shared.activeAccountID == accountID ? TDLib.shared.activeAccount?.userID : nil
        self.accountUserID = accountUserID
        self.restorationIdentity = PeerProfileRestorationIdentity(
            origin: TdUpdateSource(accountID: accountID, clientID: client.id), actorID: accountUserID,
        )
        let restoration = restoration.flatMap {
            $0.matches(accountID: accountID, actorID: accountUserID, chatID: customChat.id, topic: topic) ? $0 : nil
        }
        self.restoration = restoration
        self.restoredViewport = restoration?.viewport
        if let restoration {
            self.messagesByID = Dictionary(
                restoration.messages.map { ($0.id, $0) },
                uniquingKeysWith: { _, latest in latest },
            )
            self.oldestMessageID = restoration.cursor
            self.hasMore = restoration.hasMore
            self.sharedTotalMessageCount = restoration.total
            self.historyError = restoration.error
            self.currentBioText = restoration.bio
            self.currentDetailTexts = restoration.details
        }
        let isSelfProfile = accountUserID.map { customChat.user?.id == $0 } == true
        self.isSelfProfile = isSelfProfile
        self.isMyProfile = isMyProfile && isSelfProfile
        self.currentChatTitle = self.isMyProfile
            ? customChat.user.map(Self.userName) ?? customChat.displayTitle
            : customChat.displayTitle
        self.currentChatPhotoInfo = customChat.chat.photo
        self.currentUserProfilePhoto = customChat.user?.profilePhoto
        if self.isMyProfile {
            // PeerInfoHeaderNode shows the account itself as online.
            self.currentStatusText = L10n.telegram("Presence.online")
            self.currentStatusIsOnline = true
        } else {
            self.currentStatusText = isSelfProfile ? "" : Self.statusText(for: customChat)
            if !isSelfProfile, case .user(let user) = customChat.type {
                self.currentStatusIsOnline = Self.isOnline(user.status)
            }
        }
        super.init(nibName: nil, bundle: nil)
        observeClientOwnership()
    }

    @available(*, unavailable) required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        infoTask?.cancel()
        avatarHistoryTask?.cancel()
        avatarReconciliationTask?.cancel()
        chatMetadataTask?.cancel()
        permissionTask?.cancel()
        historyTask?.cancel()
        sharedTabCountTask?.cancel()
        groupsInCommonTask?.cancel()
        similarCountTask?.cancel()
        similarTask?.cancel()
        moreMenuTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L10n.betterTG("Profile.Title")
        // PeerInfoHeaderNode: the bar has no title until the name scrolls under it.
        navigationItem.title = ""
        view.backgroundColor = .systemBackground
        configureHeader()
        configureCollectionView()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in self.applyProfileColor() }
        configureDataSource()
        configureSharedMessageRefresh()
        observeAccount()
        handleClientReadiness(restorationIdentity.readySource)
        loadProfileInfo()
        loadCommunity()
        if restoration != nil {
            applySnapshot(animated: false) { [weak self] in
                self?.restoredSnapshotApplied = true
                self?.restoreViewportIfNeeded()
            }
        } else {
            // The first pane loads once the counts show which panes have content.
            applySnapshot()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
        navigationController?.navigationBar.prefersLargeTitles = false
        refreshInfoPermission()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !contextIsCurrent {
            handleAccountChange()
            return
        }
        resumeSharedHistoryIfNeeded()
        // Gallery selection grants only the members actually opened in this profile route.
        for cell in collectionView.visibleCells.compactMap({ $0 as? SharedMediaGridCell }) {
            cell.refreshRevealState()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isLeavingNavigation || navigationController?.isBeingDismissed == true else { return }
        sharedMessageRefresh?.stop()
        cancelSharedItemDownload(cancelInTDLib: true)
        metadataPreparation.cancel()
        avatarHistoryTask?.cancel()
        avatarReconciliationTask?.cancel()
        avatarHistoryRequestID = nil
        avatarReconciliationRequestID = nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateProfileHeaderLayout()
        restoreViewportIfNeeded()
    }

    #if DEBUG
    static func verifyUnloadedMembersParent() throws {
        guard let accountID = TDLib.shared.activeAccountID, let actorID = TDLib.shared.activeAccount?.userID else {
            throw PeerProfileMembersRestorationProbe
                .Failure(description: "unloaded parent probe requires an active account")
        }
        let client = TDLib.shared.activeClient
        let origin = TdUpdateSource(accountID: accountID, clientID: client.id)
        var expectedReady: TdUpdateSource?
        var replayedReadiness = false
        let readiness = TDLib.shared.readyClientChanges.prefix(1).sink {
            expectedReady = $0
            replayedReadiness = true
        }
        defer { readiness.cancel() }
        let chat = ProbeFixtures.chat(
            .init(isPinned: false, list: .chatListMain, order: 1, source: nil),
            title: "Retained profile",
            id: 8,
        )
        let seed = PeerProfileRestorationState(
            source: origin,
            actorID: actorID,
            chatID: 8,
            topic: nil,
            tab: .files,
            messages: [],
            cursor: 61,
            hasMore: true,
            total: 200,
            error: nil,
            resumePage: true,
            bio: "accepted bio",
            details: ["accepted detail"],
            viewport: .init(messageID: 70, minY: -12, distanceFromTop: 600),
        )
        let parent = PeerProfileViewController(
            customChat: chat,
            topic: nil,
            client: client,
            accountID: accountID,
            restoration: seed,
        )
        try PeerProfileMembersRestorationProbe.require(
            !parent.isViewLoaded && replayedReadiness
            && parent.restorationIdentity.readySource == expectedReady,
            "init did not admit client ownership independently of view load",
        )
        for nextID in [client.id &+ 1, client.id &+ 2] {
            let next = TdUpdateSource(accountID: accountID, clientID: nextID)
            parent.handleClientSource(next, actorID: actorID)
            parent.handleClientReadiness(nil)
            try PeerProfileMembersRestorationProbe.require(
                !parent.restorationIdentity.accepts(next, current: next, actorID: actorID),
                "unloaded parent admitted pre-ready epoch",
            )
            parent.handleClientReadiness(next)
            guard let retained = parent.restorationState() else {
                throw PeerProfileMembersRestorationProbe.Failure(description: "unloaded parent lost transferable state")
            }
            try PeerProfileMembersRestorationProbe.require(
                !parent.isViewLoaded && parent.sharedMessageRefresh == nil
                && parent.infoTask == nil && parent.historyTask == nil && parent.permissionTask == nil
                && parent.restorationIdentity.accepts(next, current: next, actorID: actorID)
                && retained.source == origin && retained.tab == .files && retained.cursor == 61
                && retained.viewport.messageID == 70 && retained.viewport.minY == -12 && retained.resumePage,
                "unloaded parent epoch lost readiness/state or started view-owned work",
            )
        }
        let foreign = TdUpdateSource(accountID: UUID(), clientID: client.id &+ 3)
        parent.handleClientSource(foreign, actorID: actorID)
        parent.handleClientSource(origin, actorID: actorID)
        try PeerProfileMembersRestorationProbe.require(
            parent.restorationIdentity.revoked && !parent.isViewLoaded,
            "unloaded parent account ABA revived",
        )
    }
    #endif

    private static func statusText(for customChat: CustomChat) -> String {
        switch customChat.type {
        case .bot(let user):
            // PeerInfoData's `.bot`: the bot's monthly users once Telegram counts any.
            if case .userTypeBot(let bot) = user.type, bot.activeUserCount > 0 {
                L10n.telegramPlural("Conversation.StatusBotSubscribers", count: bot.activeUserCount)
            } else {
                L10n.telegram("Bot.GenericBotStatus")
            }
        case .user(let user):
            statusText(for: user.status)
        case .group(let group):
            memberCountText(group.memberCount, isChannel: false)
        case .supergroup(let group):
            kindText(isChannel: group.isChannel, isForum: group.isForum)
        }
    }

    private static func memberCountText(_ count: Int, isChannel: Bool) -> String {
        L10n.telegramPlural(isChannel ? "Conversation.StatusSubscribers" : "Conversation.StatusMembers", count: count)
    }

    private static func kindText(isChannel: Bool, isForum: Bool) -> String {
        if isChannel { return L10n.telegram("Channel.Status") }
        return isForum ? L10n.betterTG("Profile.ForumStatus") : L10n.telegram("Group.Status")
    }

    private static func isOnline(_ status: UserStatus) -> Bool {
        UserPresenceText.text(for: status).isOnline
    }

    /// PeerInfoScreen's presence, as the chat's header and the contact lists word it: an offline user's last seen
    /// time, not "a long time ago".
    private static func statusText(for status: UserStatus) -> String {
        UserPresenceText.text(for: status).text
    }

    private static func chatPhotoItems(_ messages: [Message]) -> [ProfileAvatarGalleryItem] {
        messages.compactMap { message in
            guard case .messageChatChangePhoto(let change) = message.content else { return nil }
            return ProfileAvatarGalleryItem(photo: change.photo)
        }
    }

    private static func groupSubtitle(_ chat: CustomChat) -> String? {
        let count = chat.supergroup?.memberCount ?? chat.group?.memberCount ?? 0
        guard count > 0 else { return nil }
        return memberCountText(count, isChannel: chat.supergroup?.isChannel == true)
    }

    private static func voiceSenderTitle(of message: Message, client: TDLibClient) async -> String? {
        switch message.senderId {
        case .messageSenderUser(let sender):
            guard let user = try? await client.getUser(userId: sender.userId) else { return nil }
            return ServiceMessageText.displayTitle(user)
        case .messageSenderChat(let sender):
            return try? await client.getChat(chatId: sender.chatId).title
        }
    }

    /// RecommendedPeersListEntry: a channel's subscribers or a bot's monthly users, when known.
    private static func similarSubtitle(_ chat: CustomChat) -> String? {
        if let bot = chat.bot {
            guard bot.activeUserCount > 0 else { return nil }
            return L10n.telegramPlural("SharedMedia.SimilarBot.Users", count: bot.activeUserCount)
        }
        let count = chat.supergroup?.memberCount ?? 0
        guard count > 0 else { return nil }
        return L10n.telegramPlural("SharedMedia.SimilarChannel.Subscribers", count: count)
    }

    /// The user's first and last name, as My Profile's title.
    private static func userName(_ user: User) -> String {
        [user.firstName, user.lastName].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func saveStoryOrder(
        client: TDLibClient,
        chatID: Int64,
        albumID: Int?,
        ids: [Int],
        pinned: [Int],
    ) async throws {
        guard let albumID else {
            _ = try await client.send(TDNativeRequests.setChatPinnedStories(chatId: chatID, storyIds: pinned))
            return
        }
        _ = try await client.send(TDNativeRequests.reorderStoryAlbumStories(
            chatId: chatID, storyAlbumId: albumID, storyIds: ids,
        ))
    }

    /// The file a shared message carries and the name it is shared under.
    private static func shareableFile(of message: Message) -> (File, String)? {
        func named(_ name: String, fallback: String) -> String {
            let last = URL(filePath: name).lastPathComponent
            return last.isEmpty ? fallback : last
        }
        let id = message.id
        switch message.content {
        case .messagePhoto(let content):
            guard let size = content.photo.sizes.max(by: { $0.width * $0.height < $1.width * $1.height }) else {
                return nil
            }
            return (size.photo, "photo-\(id).jpg")
        case .messageVideo(let content):
            return (content.video.video, named(content.video.fileName, fallback: "video-\(id).mp4"))
        case .messageAnimation(let content):
            return (content.animation.animation, named(content.animation.fileName, fallback: "animation-\(id).mp4"))
        case .messageDocument(let content):
            return (content.document.document, named(content.document.fileName, fallback: "file-\(id)"))
        case .messageAudio(let content):
            return (content.audio.audio, named(content.audio.fileName, fallback: "audio-\(id).mp3"))
        case .messageVoiceNote(let content):
            return (content.voiceNote.voice, "voice-\(id).ogg")
        case .messageVideoNote(let content):
            return (content.videoNote.video, "video-note-\(id).mp4")
        default:
            return nil
        }
    }

    /// The addresses a link pane's message carries: its preview's, or the URLs in its text.
    private static func linkAddresses(in message: Message) -> [URL] {
        guard case .messageText(let content) = message.content else { return [] }
        if let preview = content.linkPreview, let url = URL(string: preview.url) { return [url] }
        let text = content.text.text as NSString
        return content.text.entities.compactMap { entity -> URL? in
            switch entity.type {
            case .textEntityTypeTextUrl(let link): URL(string: link.url)
            case .textEntityTypeUrl:
                URL(string: text.substring(with: NSRange(location: entity.offset, length: entity.length)))
            default: nil
            }
        }
    }

    /// GiftsListView's grid: square tiles 10 pt apart, 16 pt in from the sides, three to a row, or five on a wide
    /// window.
    private static func giftsSection(width: CGFloat) -> NSCollectionLayoutSection {
        let sideInset: CGFloat = 16
        let spacing: CGFloat = 10
        let columns = width > 480 ? 5 : 3
        let side = floor((width - sideInset * 2 - spacing * CGFloat(columns - 1)) / CGFloat(columns))
        let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(
            widthDimension: .absolute(side),
            heightDimension: .absolute(side),
        ))
        let group = NSCollectionLayoutGroup.horizontal(
            layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(side)),
            repeatingSubitem: item,
            count: columns,
        )
        group.interItemSpacing = .fixed(spacing)
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = spacing
        section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: sideInset, bottom: 16, trailing: sideInset)
        return section
    }

    /// Media keeps to one kind for Show Photos or Show Videos; other panes keep their tab's filter.
    private static func mediaIncludes(tab: SharedTab, contentType: MediaContentType) -> ((Message) -> Bool?)? {
        guard tab == .media, contentType != .photoOrVideo else { return nil }
        return { message in
            switch message.content {
            case .messagePhoto: contentType == .photo
            case .messageVideo: contentType == .video
            default: false
            }
        }
    }

    /// The chat's photo and video counts; `-ui-probe-media-kinds` offers Show Photos and Show Videos on a chat
    /// without both.
    private static func probedMediaCounts(_ photos: Int, _ videos: Int) -> (Int, Int) {
        #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-ui-probe-media-kinds") {
                return (max(photos, 1), max(videos, 1))
            }
        #endif
        return (photos, videos)
    }

    /// The video's local path once downloaded; the probe's file stands in for any.
    private static func videoPath(fileID: Int, priority: Int, client: TDLibClient) async -> String? {
        #if DEBUG
            if let probe = probeVideoAvatarPath { return probe }
        #endif
        guard let file = try? await client.downloadFile(
            fileId: fileID,
            priority: priority,
            offset: 0,
            limit: 0,
            synchronous: true,
        ), file.local.isDownloadingCompleted, !file.local.path.isEmpty else { return nil }
        return file.local.path
    }

    /// Plays the video muted and looping in the layer from the timestamp, and returns its looper.
    private static func loopVideo(
        at path: String,
        from timestamp: Double,
        in layer: AVPlayerLayer,
        frame: CGRect,
    ) async -> AVPlayerLooper {
        let player = AVQueuePlayer()
        player.isMuted = true
        let looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: URL(filePath: path)))
        if timestamp > 0 {
            await player.seek(to: CMTime(seconds: timestamp, preferredTimescale: 600))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = frame
        CATransaction.commit()
        layer.player = player
        layer.isHidden = false
        player.play()
        return looper
    }

    // getChatPostedToChatPageStories a page at a time, from the pinned and newest stories on.

    /// `-ui-probe-story-albums`' made-up albums, numbered from 9 000 001. Read at run time: a constant `false` in
    /// release builds would leave the probe's branch as dead code the compiler warns about.
    private static func isProbeStoryAlbum(_ albumID: Int?) -> Bool {
        #if DEBUG
            (albumID ?? 0) >= 9_000_001
        #else
            false
        #endif
    }

    /// Whether this is the account's own Saved Messages profile, which View as Chats goes back to.
    func showsSavedMessages(chatID: Int64) -> Bool {
        isSavedMessagesProfile && topic == nil && customChat.id == chatID
    }

    func scrollViewWillBeginDragging(_: UIScrollView) {
        sharedViewportGeneration &+= 1
        let hadPendingViewport = restoredViewport != nil
        restoredViewport = nil
        sharedMessageRefresh?.start()
        if hadPendingViewport, restoration?.shouldResumePage == true { loadMore() }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { retryClientRestoration() }
        // A pull past the threshold opens the photo, as PeerInfoScreen's header expands on release.
        let pull = -(scrollView.contentOffset.y + scrollView.adjustedContentInset.top)
        if pull > Self.avatarExpandPullDistance, !isAvatarExpanded, avatarGalleryIsAvailable,
           storyRingView.style == nil
        {
            setAvatarExpanded(true)
        }
    }

    func scrollViewDidEndDecelerating(_: UIScrollView) { retryClientRestoration() }

    func prepareReplacementForReadyClient(_ source: TdUpdateSource) -> PreparedClientNavigationReplacement? {
        guard canRestoreClient(source), let state = restorationState() else { return nil }
        let host = restorationHost(state: state, source: source)
        guard host != nil || opensChatItself else { return nil }
        guard let preparedMetadata, preparedMetadata.0 == source else {
            prepareClientMetadata(source)
            return nil
        }
        let makeReplacement = { [weak host] () -> PeerProfileViewController? in
            if let host { return host.makeProfile(customChat: preparedMetadata.1, restoration: state) }
            let client = TDLib.shared.activeClient
            guard client.id == source.clientID else { return nil }
            let replacement = PeerProfileViewController(
                customChat: preparedMetadata.1, topic: self.topic, client: client, accountID: source.accountID,
                restoration: state, isMyProfile: self.isMyProfile,
            )
            replacement.configureOpensChatItself()
            return replacement
        }
        let hostIdentity = host.map(ObjectIdentifier.init)
        return PreparedClientNavigationReplacement(
            preflight: { [weak self] in
                guard let self else { return false }
                return canRestoreClient(source)
                    && restorationHost(state: state, source: source).map(ObjectIdentifier.init) == hostIdentity
            },
            commit: { [self] in
                guard canRestoreClient(source),
                      restorationHost(state: state, source: source).map(ObjectIdentifier.init) == hostIdentity,
                      let replacement = makeReplacement()
                else { return nil }
                if let membersChild, navigationController?.topViewController === membersChild {
                    guard membersChild.canRetain(
                        parent: self,
                        accountID: accountID,
                        actorID: accountUserID,
                        chatID: customChat.id,
                    ),
                          membersChild.transferParent(from: self, to: replacement) else { return nil }
                    replacement.membersChild = membersChild
                }
                clientOwnerRetired = true
                metadataPreparation.cancel()
                cancelSharedItemDownload(cancelInTDLib: false)
                historyRequest.invalidate()
                historyTask?.cancel()
                sharedTabCountTask?.cancel()
                groupsInCommonTask?.cancel()
                similarCountTask?.cancel()
                similarTask?.cancel()
                infoTask?.cancel()
                permissionTask?.cancel()
                chatMetadataTask?.cancel()
                avatarHistoryTask?.cancel()
                avatarReconciliationTask?.cancel()
                avatarHistoryRequestID = nil
                avatarReconciliationRequestID = nil
                sharedMessageRefresh?.stop()
                cancellables.removeAll()
                if isViewLoaded {
                    avatarView.prepareForReuse()
                    collectionView.visibleCells.compactMap { $0 as? SharedMediaGridCell }.forEach { $0.pauseLoading() }
                }
                #if DEBUG
                log("Profile client restoration: replacement accepted")
                #endif
                return replacement
            },
        )
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        if currentSharedTab == .savedChats {
            collectionView.deselectItem(at: indexPath, animated: true)
            guard contextIsCurrent, let id = dataSource.itemIdentifier(for: indexPath) else { return }
            savedChatsPane?.open(id)
            return
        }
        if currentSharedTab == .members {
            collectionView.deselectItem(at: indexPath, animated: true)
            guard contextIsCurrent, let id = dataSource.itemIdentifier(for: indexPath) else { return }
            membersPane?.open(id)
            return
        }
        if currentSharedTab.isSimilar {
            // PeerInfoRecommendedPeersPane opens the channel or the bot (`openPeer`).
            guard contextIsCurrent, let id = dataSource.itemIdentifier(for: indexPath), let chat = similarByID[id]
            else { return }
            NavigationStorage.shared.push(.customChat(chat))
            return
        }
        if currentSharedTab == .gifts {
            collectionView.deselectItem(at: indexPath, animated: true)
            // While reordering, a tap pins an upgraded gift after the pinned ones, as GiftsListView does.
            if isReorderingGifts {
                guard let id = dataSource.itemIdentifier(for: indexPath), let giftsPane,
                      giftsPane.canPinWhileReordering(id) else { return }
                if giftsPane.pinWhileReordering(id, limit: Self.giftPinLimit) {
                    giftOrderChanged = true
                    applySnapshot()
                } else {
                    TelegramUndoToast.show(
                        text: L10n.telegramPlural(
                            "PeerInfo.Gifts.ToastPinLimit.Text",
                            count: Self.giftPinLimit,
                            formattedCount: "\(Self.giftPinLimit)",
                        ),
                        in: view, bottomInset: 12, undo: nil,
                    )
                }
                return
            }
            // GiftsListView opens GiftViewScreen for the tapped gift.
            guard contextIsCurrent, !isReorderingGifts, let id = dataSource.itemIdentifier(for: indexPath),
                  let gift = giftsPane?.gift(for: id) else { return }
            GiftInfoViewController.present(
                gift,
                isOwnProfile: isMyProfile,
                isPremium: customChat.user?.isPremium == true,
                emojiStatus: customChat.user?.emojiStatus,
                client: client,
                from: self,
            ) { [weak self] in self?.giftsPane?.reload() }
            return
        }
        if currentSharedTab.isStories {
            guard contextIsCurrent, let id = dataSource.itemIdentifier(for: indexPath) else { return }
            if var selected = selectedPostIDs {
                if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
                selectedPostIDs = selected
                updatePostSelection()
                return
            }
            openPost(Int(id), sourceView: collectionView.cellForItem(at: indexPath))
            return
        }
        if currentSharedTab == .groupsInCommon {
            // Telegram's Groups pane opens the group (`PeerInfoGroupsInCommonPaneNode`).
            guard contextIsCurrent, let id = dataSource.itemIdentifier(for: indexPath), let chat = groupsByID[id]
            else { return }
            NavigationStorage.shared.push(.customChat(chat))
            return
        }
        guard let id = dataSource.itemIdentifier(for: indexPath),
              let message = messagesByID[id]
        else { return }
        if var selected = selectedMessageIDs {
            if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
            selectedMessageIDs = selected
            updateMessageSelection()
            return
        }
        let performed = sharedMessageRefresh?.perform(id: id) {
            if currentSharedTab == .media, SharedMediaGridPreview.opensGallery(message) {
                openMediaGallery(selectedMessage: message)
            } else if !currentSharedTab.isGrid, openSharedItem(message) {
                // Telegram opens a file, plays a track or voice message and opens a link from the list
                // (`PeerInfoScreenOpenMessage`).
            } else {
                // Rich and paid media messages share the photo and video index, and the gallery plays only photo and
                // video messages: these, GIFs and video messages open where they were sent.
                onOpenMessage?(message.id)
            }
        }
        if performed != true { sharedMessageRefresh?.retry() }
    }

    func collectionView(_: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? SharedMediaGridCell)?.resumeLoading()
        (cell as? ProfileGiftCell)?.setPlaybackVisible(true)
        if currentSharedTab.filter != nil, let id = dataSource.itemIdentifier(for: indexPath) {
            cell.setSharedSelectionMark(
                isSelecting: selectedMessageIDs != nil,
                isSelected: selectedMessageIDs?.contains(id) == true,
                isGrid: currentSharedTab.isGrid,
            )
        }
        let itemCount =
            switch currentSharedTab {
            case .groupsInCommon: groupsInCommon.count
            case .archivedPosts,
                 .posts: posts.count
            case .members: membersPane?.items.count ?? 0
            case .savedChats: savedChatsPane?.items.count ?? 0
            case .gifts: giftsPane?.items.count ?? 0
            case .similarBots,
                 .similarChannels: similarChats.count
            case .audio,
                 .files,
                 .gifs,
                 .links,
                 .media,
                 .voice: messagesByID.count
            }
        guard historyError == nil, indexPath.item >= max(0, itemCount - 6) else { return }
        loadMore()
    }

    func collectionView(
        _: UICollectionView,
        didEndDisplaying cell: UICollectionViewCell,
        forItemAt _: IndexPath,
    ) {
        (cell as? SharedMediaGridCell)?.pauseLoading()
        (cell as? ProfileGiftCell)?.setPlaybackVisible(false)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateProfileCoverTopFill()
        updateHeaderCollapse()
        // Scrolling into the list closes the expanded photo.
        if isAvatarExpanded, scrollView.isDragging,
           scrollView.contentOffset.y + scrollView.adjustedContentInset.top > expandedPhotoContainer.bounds.height * 0.5
        {
            setAvatarExpanded(false)
        }
        // PeerInfoVisualMediaPaneNode's panes (media, files, music, voice) and PeerInfoStoryPaneNode's grids have the
        // scroller; only Media opens the calendar from it.
        if [.media, .files, .audio, .voice].contains(currentSharedTab) || currentSharedTab.isStories {
            scrollingArea.update(isScrolling: scrollView.isDragging || scrollView.isDecelerating)
        } else {
            scrollingArea.hide(animated: false)
        }
        guard historyError != nil,
              scrollView.isDragging || scrollView.isDecelerating
        else { return }
        let visibleBottom = scrollView.contentOffset.y + scrollView.bounds.height - scrollView.adjustedContentInset
            .bottom
        guard scrollView.contentSize.height - visibleBottom < 160 else { return }
        loadMore()
    }

    func canRestoreMembers(_ child: PeerProfileMembersViewController, source: TdUpdateSource) -> Bool {
        contextIsCurrent && navigationClientSource == source && membersChild === child
            && child.canRetain(parent: self, accountID: accountID, actorID: accountUserID, chatID: customChat.id)
    }

    func makeRestoredMembers(
        _ child: PeerProfileMembersViewController, state: PeerProfileMembersRestorationState, source: TdUpdateSource,
    ) -> PeerProfileMembersViewController? {
        guard canRestoreMembers(child, source: source), state.source.accountID == accountID,
              state.actorID == accountUserID, state.chatID == customChat.id,
              let memberSource = membersSource(administrators: state.administrators) else { return nil }
        let replacement = PeerProfileMembersViewController(
            accountID: accountID, accountUserID: accountUserID, client: client,
            source: memberSource, title: profileTitle(), restoration: state,
        )
        replacement.attach(to: self)
        membersChild = replacement
        return replacement
    }

    /// Sets the callbacks a hosting chat would set, for a profile opened away from its own chat.
    func configureOpensChatItself() {
        opensChatItself = true
        onOpenMessage = { [weak self] messageID in self?.openChat(targetMessageID: messageID) }
        onSearch = { [weak self] in self?.openChatSearch() }
    }

    func collectionView(
        _: UICollectionView,
        targetIndexPathForMoveOfItemFromOriginalIndexPath _: IndexPath,
        atCurrentIndexPath current: IndexPath,
        toProposedIndexPath proposed: IndexPath,
    ) -> IndexPath {
        let range = reorderableRange()
        guard !range.isEmpty else { return current }
        return IndexPath(
            item: min(max(proposed.item, range.lowerBound), range.upperBound - 1),
            section: proposed.section,
        )
    }

    /// The peer's photos, the gallery's list, for paging the expanded photo in place.
    private func loadExpandedPhotos() {
        let client = client
        expandedPhotosTask = Task { [weak self] in
            guard let payload = try? await self?.loadAvatarGalleryPayload(client: client),
                  let self, !Task.isCancelled, isAvatarExpanded
            else { return }
            var items = payload.items
            #if DEBUG
                if Self.probeRepeatsExpandedPhotos { items = items + items + items }
            #endif
            expandedPhotos = items
            expandedPhotoIndex = 0
            expandedPhotoIndicator.configure(count: items.count, current: 0)
            playExpandedVideo(payload.items.first)
        }
    }

    /// The full photo's animation when it is the photo shown (a user's personal or public photo isn't), under Autoplay
    /// Videos; it downloads and loops muted over the still from its main frame.
    private func updateHeaderVideo() {
        var animation = currentProfilePhoto?.animation
        if let shown = currentUserProfilePhoto, shown.id != currentProfilePhoto?.id { animation = nil }
        if !EnergyUsage.shared.allows(.autoplayVideo) { animation = nil }
        var fileID = animation?.file.id
        #if DEBUG
            if Self.probeVideoAvatarPath != nil, currentProfilePhoto != nil { fileID = -1 }
        #endif
        guard fileID != headerVideoFileID else { return }
        headerVideoTask?.cancel()
        headerVideoLooper?.disableLooping()
        headerVideoLooper = nil
        headerVideoLayer.player = nil
        headerVideoLayer.isHidden = true
        headerVideoFileID = fileID
        guard let fileID else { return }
        if headerVideoLayer.superlayer == nil {
            headerVideoLayer.videoGravity = .resizeAspectFill
            avatarView.layer.addSublayer(headerVideoLayer)
        }
        let client = client
        let timestamp = animation?.mainFrameTimestamp ?? 0
        headerVideoTask = Task { [weak self] in
            guard let path = await Self.videoPath(fileID: fileID, priority: 8, client: client),
                  let self, !Task.isCancelled, headerVideoFileID == fileID
            else { return }
            let looper = await Self.loopVideo(at: path, from: timestamp, in: headerVideoLayer, frame: avatarView.bounds)
            guard !Task.isCancelled, headerVideoFileID == fileID else { return looper.disableLooping() }
            headerVideoLooper = looper
        }
    }

    /// Downloads the item's video and plays it muted and looping from its main frame; a still photo stops it.
    private func playExpandedVideo(_ item: ProfileAvatarGalleryItem?) {
        expandedVideoTask?.cancel()
        expandedVideoLooper?.disableLooping()
        expandedVideoLooper = nil
        expandedVideoLayer.player = nil
        expandedVideoLayer.isHidden = true
        var fileID = item?.animation?.file.id
        #if DEBUG
            if Self.probeVideoAvatarPath != nil, item != nil { fileID = -1 }
        #endif
        guard let fileID else { return }
        let client = client
        let timestamp = item?.animation?.mainFrameTimestamp ?? 0
        expandedVideoTask = Task { [weak self] in
            guard let path = await Self.videoPath(fileID: fileID, priority: 16, client: client),
                  let self, !Task.isCancelled, isAvatarExpanded
            else { return }
            let looper = await Self.loopVideo(
                at: path,
                from: timestamp,
                in: expandedVideoLayer,
                frame: expandedAvatarView.bounds,
            )
            guard !Task.isCancelled else { return looper.disableLooping() }
            expandedVideoLooper = looper
        }
    }

    /// PeerInfoAvatarListContainerNode's taps: the left third goes back, the right third forward, the middle opens
    /// the gallery.
    @objc private func expandedAvatarTapped(_ gesture: UITapGestureRecognizer) {
        let x = gesture.location(in: expandedPhotoContainer).x
        let width = expandedPhotoContainer.bounds.width
        let step = x < width / 3 ? -1 : x > width * 2 / 3 ? 1 : 0
        guard step != 0, expandedPhotos.count > 1 else {
            avatarPressed()
            return
        }
        showExpandedPhoto(step: step)
    }

    /// A swipe pages the expanded photo as the side taps do: to the left for the next one.
    @objc private func expandedAvatarSwiped(_ gesture: UISwipeGestureRecognizer) {
        guard expandedPhotos.count > 1 else { return }
        showExpandedPhoto(step: gesture.direction == .left ? 1 : -1)
    }

    private func showExpandedPhoto(step: Int) {
        expandedPhotoIndex = (expandedPhotoIndex + step + expandedPhotos.count) % expandedPhotos.count
        let item = expandedPhotos[expandedPhotoIndex]
        // PeerInfoAvatarListContainerNode slides the next photo in from the side it comes from.
        let transition = CATransition()
        transition.type = .push
        transition.subtype = step > 0 ? .fromRight : .fromLeft
        transition.duration = 0.25
        transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        expandedAvatarView.layer.add(transition, forKey: "page")
        expandedAvatarView.configure(
            file: item.largestSize?.photo,
            minithumbnail: item.minithumbnail,
            placeholder: customChat.telegramAvatarPlaceholder,
            usesPeerPhotoForSavedMessages: isSelfProfile,
            accountID: accountID,
            accountUserID: accountUserID,
            client: client,
        )
        expandedPhotoIndicator.configure(count: expandedPhotos.count, current: expandedPhotoIndex)
        playExpandedVideo(item)
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func setAvatarExpanded(_ expanded: Bool) {
        guard isAvatarExpanded != expanded else { return }
        isAvatarExpanded = expanded
        if expanded {
            expandedAvatarView.configure(
                file: displayedAvatarFile,
                minithumbnail: displayedAvatarMinithumbnail,
                placeholder: customChat.telegramAvatarPlaceholder,
                usesPeerPhotoForSavedMessages: isSelfProfile,
                accountID: accountID,
                accountUserID: accountUserID,
                client: client,
            )
        }
        for constraint in avatarSizeConstraints {
            constraint.constant = expanded ? 0 : 96
        }
        expandedPhotosTask?.cancel()
        playExpandedVideo(nil)
        expandedPhotos = []
        expandedPhotoIndex = 0
        expandedPhotoIndicator.configure(count: 0, current: 0)
        if expanded { loadExpandedPhotos() }
        // The name and status move onto the photo while it is open.
        expandedNameView.configure(
            title: profileTitle(),
            status: currentStatusText.isEmpty ? nil : displayedStatusText,
        )
        titleRow.isHidden = expanded
        statusLabel.isHidden = currentStatusText.isEmpty || expanded
        // PeerInfoAvatarTransformContainerNode's morph: the square starts as the round photo, where it was, and opens
        // into place as its corners straighten.
        if expanded {
            let start = avatarView.convert(avatarView.bounds, to: collectionView)
            UIView.performWithoutAnimation {
                expandedPhotoContainer.frame = start
                expandedPhotoContainer.layer.cornerRadius = start.width / 2
                expandedPhotoContainer.alpha = 1
                expandedPhotoContainer.layoutIfNeeded()
            }
        }
        UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0) {
            self.expandedPhotoContainer.alpha = expanded ? 1 : 0
            self.expandedPhotoContainer.layer.cornerRadius = 0
            self.profileHeaderView.layoutIfNeeded()
            self.updateProfileHeaderLayout()
            self.expandedPhotoContainer.layoutIfNeeded()
        }
        updateProfileCoverTopFill()
    }

    /// addGiftsToCollection: AddGiftsScreen over the profile's gifts, then the picked ones join the collection.
    private func presentAddGifts(toCollection id: Int) {
        guard let giftsPane else { return }
        let inCollection = giftsPane.collections.first { $0.id == id }?.giftCount ?? 0
        let picker = GiftSelectionViewController(
            ownerID: giftsPane.owner, collectionID: id, remainingCount: max(0, 1000 - inCollection), client: client,
        )
        picker.onAdd = { [weak self] giftIDs in
            guard let self else { return }
            self.giftsPane?.addGifts(giftIDs, toCollection: id, host: self)
        }
        let navigation = UINavigationController(rootViewController: picker)
        navigation.sheetPresentationController?.detents = [.large()]
        present(navigation, animated: true)
    }

    /// The folder tab's view with its handlers.
    /// PeerInfoGiftsPaneNode's TabSelectorComponent: All Gifts, then the profile's collections.
    private func configureGiftCollectionTabs(_ view: StoryAlbumTabsView?) {
        guard let giftsPane else { return }
        view?.configure(
            albums: giftsPane.collections.map { (id: $0.id, name: $0.name) },
            selectedID: giftsPane.selectedCollectionID,
            allTitle: L10n.telegram("PeerInfo.Gifts.Collections.All"),
            addTitle: "+ " + L10n.telegram("PeerInfo.Gifts.Collections.Add"),
            onSelect: { [weak self] id in
                guard let self, let giftsPane = self.giftsPane else { return }
                giftsPane.selectCollection(id)
                for view in collectionView
                    .visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionHeader)
                {
                    configureGiftCollectionTabs(view as? StoryAlbumTabsView)
                }
            },
            onAdd: isMyProfile && !isReorderingGifts
                ? { [weak self] in self?.presentCreateGiftCollection(giftIDs: []) }
                : nil,
            onMenu: isMyProfile
                ? { [weak self] id, source, gesture in
                    self?.openGiftCollectionMenu(id, source: source, gesture: gesture)
                }
                : nil,
            onReorder: isMyProfile && isReorderingGifts
                ? { [weak self] order in
                    self?.giftsPane?.setCollectionOrder(order)
                    self?.giftCollectionOrderChanged = true
                }
                : nil,
        )
    }

    /// PeerInfoGiftsPaneNode.createCollection: a name of at most 12 characters, then the collection, shown; at the
    /// limit (the app config's stargifts_collections_limit, 6 by default) Limit Reached instead.
    private func presentCreateGiftCollection(giftIDs: [String]) {
        if let giftsPane, giftsPane.collections.count >= Self.giftCollectionsLimit {
            let alert = UIAlertController(
                title: L10n.telegram("PeerInfo.Gifts.CollectionLimitReached.Title"),
                message: L10n.telegram("PeerInfo.Gifts.CollectionLimitReached.Text"),
                preferredStyle: .alert,
            )
            alert.addAction(UIAlertAction(title: L10n.telegram("Common.OK"), style: .default))
            present(alert, animated: true)
            return
        }
        presentAlbumNamePrompt(
            title: L10n.telegram("PeerInfo.Gifts.CreateCollection.Title"),
            text: L10n.telegram("PeerInfo.Gifts.CreateCollection.Text"),
            name: "",
            placeholder: L10n.telegram("PeerInfo.Gifts.CreateCollection.Placeholder"),
            limit: 12,
        ) { [weak self] name in
            guard let self else { return }
            giftsPane?.createCollection(name: name, giftIDs: giftIDs, host: self)
        }
    }

    /// The collection's link, `https://t.me/<username>/c/<id>`, for a profile with a username.
    private func giftCollectionLink(_ id: Int) -> URL? {
        let username = customChat.user?.usernames?.activeUsernames.first
            ?? customChat.supergroup?.usernames?.activeUsernames.first
        guard let username, !username.isEmpty else { return nil }
        return URL(string: "https://t.me/\(username)/c/\(id)")
    }

    /// Share: the collection's link through the system sheet, in place of Telegram's share screen.
    private func shareGiftCollection(_ id: Int) {
        guard let url = giftCollectionLink(id) else { return }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = view
        present(sheet, animated: true)
    }

    private func shareGiftCollectionAction(_ id: Int) -> TelegramContextMenuAction? {
        guard giftCollectionLink(id) != nil else { return nil }
        return TelegramContextMenuAction(
            title: L10n.telegram("PeerInfo.Gifts.ShareCollection"),
            image: UIImage(systemName: "square.and.arrow.up"),
        ) { [weak self] in self?.shareGiftCollection(id) }
    }

    /// openCollectionContextMenu for the account's own collections: Rename, Share for a profile with a username, and
    /// Delete Collection. Add Gifts and Reorder are not ported.
    private func openGiftCollectionMenu(_ id: Int, source: UIView, gesture: UIGestureRecognizer) {
        guard let collection = giftsPane?.collections.first(where: { $0.id == id }) else { return }
        presentTelegramContextMenu(sourceView: source, actions: [
            TelegramContextMenuAction(
                title: L10n.telegram("PeerInfo.Gifts.AddGifts"),
                image: UIImage(systemName: "plus.square.on.square"),
            ) { [weak self] in self?.presentAddGifts(toCollection: id) },
            TelegramContextMenuAction(
                title: L10n.telegram("PeerInfo.Gifts.RenameCollection"),
                image: UIImage(systemName: "pencil"),
            ) { [weak self] in
                self?.presentAlbumNamePrompt(
                    title: L10n.telegram("PeerInfo.Gifts.RenameCollection.Title"),
                    text: nil,
                    name: collection.name,
                    placeholder: L10n.telegram("PeerInfo.Gifts.CreateCollection.Placeholder"),
                    limit: 12,
                ) { [weak self] name in
                    guard let self else { return }
                    giftsPane?.renameCollection(id, to: name, host: self)
                }
            },
        ] + [shareGiftCollectionAction(id)].compactMap(\.self) + [giftsReorderAction()] + [
            TelegramContextMenuAction(
                title: L10n.telegram("PeerInfo.Gifts.DeleteCollection"),
                image: UIImage(systemName: "trash"),
                isDestructive: true,
            ) { [weak self] in self?.confirmDeleteGiftCollection(id) },
        ], tracking: gesture, presentationStyle: .menuOnly)
    }

    /// deleteCollection's sheet: "This will remove the collection." and Remove.
    private func confirmDeleteGiftCollection(_ id: Int) {
        let sheet = UIAlertController(
            title: nil, message: L10n.telegram("PeerInfo.Gifts.RemoveCollectionConfirmation"),
            preferredStyle: .actionSheet,
        )
        sheet.addAction(UIAlertAction(
            title: L10n.telegram("PeerInfo.Gifts.RemoveCollectionAction"),
            style: .destructive,
        ) {
            [weak self] _ in
            guard let self else { return }
            giftsPane?.deleteCollection(id, host: self)
        })
        sheet.addAction(UIAlertAction(title: L10n.telegram("Common.Cancel"), style: .cancel))
        sheet.popoverPresentationController?.sourceView = view
        present(sheet, animated: true)
    }

    private func configureAlbumTabs(_ view: StoryAlbumTabsView?) {
        view?.configure(
            albums: storyAlbums,
            selectedID: selectedAlbumID,
            onSelect: { [weak self] id in self?.selectAlbum(id) },
            onAdd: managesStories ? { [weak self] in self?.presentCreateAlbum(adding: []) } : nil,
            onMenu: managesStories
                ? { [weak self] id, source, gesture in
                    self?.openAlbumMenu(id, source: source, gesture: gesture)
                }
                : nil,
            onReorder: managesStories && isReorderingPosts
                ? { [weak self] order in
                    guard let self else { return }
                    let albums = storyAlbums
                    storyAlbums = order.compactMap { id in albums.first { $0.id == id } }
                    albumOrderChanged = true
                }
                : nil,
        )
    }

    /// presentAddStoryFolder: a name of at most 20 characters, then the album, opened, with any stories it adds.
    private func presentCreateAlbum(adding storyIDs: [Int]) {
        presentAlbumNamePrompt(
            title: L10n.telegram("Stories.CreateAlbum.Title"),
            text: L10n.telegram("Stories.CreateAlbum.Text"),
            name: "",
        ) { [weak self] name in
            guard let self else { return }
            let client = client
            let chatID = customChat.id
            Task { [weak self] in
                do {
                    let album = try await client.send(TDNativeRequests.createStoryAlbum(
                        storyPosterChatId: chatID, name: name, storyIds: storyIDs,
                    ))
                    guard let self, contextIsCurrent else { return }
                    storyAlbums.append((id: album.id, name: album.name))
                    selectAlbum(album.id)
                    collectionView.collectionViewLayout.invalidateLayout()
                } catch {
                    self?.presentChatListActionFailure()
                }
            }
        }
    }

    /// The album tab's context menu: Rename Album and Delete Album.
    private func openAlbumMenu(_ id: Int, source: UIView, gesture: UIGestureRecognizer) {
        guard let album = storyAlbums.first(where: { $0.id == id }) else { return }
        presentTelegramContextMenu(sourceView: source, actions: [
            TelegramContextMenuAction(
                title: L10n.telegram("BotPreviews.MenuReorder"),
                image: UIImage(systemName: "arrow.left.arrow.right"),
            ) { [weak self] in self?.setReorderingPosts(true) },
            TelegramContextMenuAction(
                title: L10n.telegram("Stories.MenuRenameAlbum"),
                image: UIImage(systemName: "pencil"),
            ) { [weak self] in self?.presentRenameAlbum(id: id, name: album.name) },
            TelegramContextMenuAction(
                title: L10n.telegram("Stories.MenuDeleteAlbum"),
                image: UIImage(systemName: "trash"),
                isDestructive: true,
            ) { [weak self] in self?.confirmDeleteAlbum(id: id, name: album.name) },
        ], tracking: gesture, presentationStyle: .menuOnly)
    }

    private func presentRenameAlbum(id: Int, name: String) {
        presentAlbumNamePrompt(
            title: L10n.telegram("Stories.EditAlbum.Title"),
            text: L10n.telegram("Stories.EditAlbum.Text"),
            name: name,
        ) { [weak self] newName in
            guard let self else { return }
            let client = client
            let chatID = customChat.id
            Task { [weak self] in
                do {
                    let album = try await client.send(TDNativeRequests.setStoryAlbumName(
                        chatId: chatID, storyAlbumId: id, name: newName,
                    ))
                    guard let self, contextIsCurrent,
                          let index = storyAlbums.firstIndex(where: { $0.id == id }) else { return }
                    storyAlbums[index].name = album.name
                    configureAlbumTabs(albumTabsView)
                } catch {
                    self?.presentChatListActionFailure()
                }
            }
        }
    }

    /// presentDeleteStoryFolder: an action sheet naming the album.
    private func confirmDeleteAlbum(id: Int, name: String) {
        let sheet = UIAlertController(
            title: L10n.telegram("Stories.DeleteAlbum.Confirmation", name),
            message: nil,
            preferredStyle: .actionSheet,
        )
        sheet.addAction(UIAlertAction(title: L10n.telegram("Stories.MenuDeleteAlbum"), style: .destructive) {
            [weak self] _ in
            guard let self else { return }
            let client = client
            let chatID = customChat.id
            Task { [weak self] in
                do {
                    _ = try await client.send(TDNativeRequests.deleteStoryAlbum(chatId: chatID, storyAlbumId: id))
                    guard let self, contextIsCurrent else { return }
                    storyAlbums.removeAll { $0.id == id }
                    if selectedAlbumID == id { selectAlbum(nil) }
                    configureAlbumTabs(albumTabsView)
                    collectionView.collectionViewLayout.invalidateLayout()
                } catch {
                    self?.presentChatListActionFailure()
                }
            }
        })
        sheet.addAction(UIAlertAction(title: L10n.telegram("Common.Cancel"), style: .cancel))
        anchorPopover(of: sheet)
        present(sheet, animated: true)
    }

    /// promptController with a title, a text and a field of at most 20 characters.
    private func presentAlbumNamePrompt(
        title: String,
        text: String?,
        name: String,
        placeholder: String = L10n.telegram("Stories.CreateAlbum.Placeholder"),
        limit: Int = 20,
        apply: @escaping (String) -> Void,
    ) {
        let alert = UIAlertController(title: title, message: text, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = name
            field.placeholder = placeholder
            field.autocapitalizationType = .sentences
        }
        alert.addAction(UIAlertAction(title: L10n.telegram("Common.Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.telegram("Common.Done"), style: .default) { [weak alert] _ in
            let value = String((alert?.textFields?.first?.text ?? "")
                .trimmingCharacters(in: .whitespaces)
                .prefix(limit))
            guard !value.isEmpty else { return }
            apply(value)
        })
        present(alert, animated: true)
    }

    /// Stories.MenuAddToAlbum's list: the albums the story isn't in, then New Album.
    private func addToAlbumAction(_ story: Story) -> TelegramContextMenuAction {
        var children = storyAlbums.filter { $0.id != selectedAlbumID }.map { album in
            TelegramContextMenuAction(title: album.name, image: UIImage(systemName: "folder")) { [weak self] in
                self?.addPosts([story.id], toAlbum: album.id)
            }
        }
        children.append(TelegramContextMenuAction(
            title: L10n.telegram("Stories.MenuNewAlbum"),
            image: UIImage(systemName: "folder.badge.plus"),
        ) { [weak self] in self?.presentCreateAlbum(adding: [story.id]) })
        return TelegramContextMenuAction(
            title: L10n.telegram("Stories.MenuAddToAlbum"),
            image: UIImage(systemName: "folder.badge.plus"),
            children: children,
        )
    }

    private func addPosts(_ storyIDs: [Int], toAlbum albumID: Int) {
        let client = client
        let chatID = customChat.id
        Task { [weak self] in
            do {
                _ = try await client.send(TDNativeRequests.addStoryAlbumStories(
                    chatId: chatID, storyAlbumId: albumID, storyIds: storyIDs,
                ))
                if let self, selectedAlbumID == albumID { reloadAlbum() }
                self?.showInfoToast(L10n.telegramPlural(
                    "Stories.ToastAddedToFolder",
                    count: storyIDs.count,
                    formattedCount: "\(storyIDs.count)",
                ))
            } catch {
                self?.presentChatListActionFailure()
            }
        }
    }

    private func removePostFromAlbum(_ storyID: Int, albumID: Int) {
        let client = client
        let chatID = customChat.id
        Task { [weak self] in
            do {
                _ = try await client.send(TDNativeRequests.removeStoryAlbumStories(
                    chatId: chatID, storyAlbumId: albumID, storyIds: [storyID],
                ))
                guard let self, contextIsCurrent, selectedAlbumID == albumID else { return }
                removePost(storyID)
            } catch {
                self?.presentChatListActionFailure()
            }
        }
    }

    /// Opens a Files, Audio or Links row's content; false when it has none and the message opens in the chat.
    private func openSharedItem(_ message: Message) -> Bool {
        switch message.content {
        case .messageDocument(let value):
            openSharedFile(value.document.document, of: message, isAudio: false, duration: 0)
            return true
        case .messageAudio(let value):
            openSharedFile(value.audio.audio, of: message, isAudio: true, duration: value.audio.duration)
            return true
        case .messageVoiceNote(let value):
            openSharedFile(value.voiceNote.voice, of: message, isAudio: true, duration: value.voiceNote.duration)
            return true
        case .messageVideoNote(let value):
            // A self-destructing round video plays only in its chat.
            guard !value.isSecret else { return false }
            openSharedFile(value.videoNote.video, of: message, isAudio: true, duration: value.videoNote.duration)
            return true
        default:
            guard let link = SharedLink(message: message) else { return false }
            open(link)
            return true
        }
    }

    private func openSharedFile(_ file: File, of message: Message, isAudio: Bool, duration: Int) {
        guard contextIsCurrent else { return }
        if file.local.isDownloadingCompleted, !file.local.path.isEmpty,
           FileManager.default.fileExists(atPath: file.local.path)
        {
            finishOpening(path: file.local.path, of: message, isAudio: isAudio, duration: duration)
            return
        }
        // A second tap on a downloading row cancels it, as the chat's file view does.
        if let download = sharedItemDownload, download.messageID == message.id {
            cancelSharedItemDownload(cancelInTDLib: true)
            return
        }
        cancelSharedItemDownload(cancelInTDLib: true)
        let client = client
        let fileID = file.id
        let messageID = message.id
        setSharedItemProgress(0, for: messageID)
        let updates = TDImageLoadingView.fileUpdates(source: restorationIdentity.origin, fileID: fileID)
            .sink { [weak self] file in
                guard let self, sharedItemDownload?.fileID == fileID, file.expectedSize > 0 else { return }
                setSharedItemProgress(Float(file.local.downloadedSize) / Float(file.expectedSize), for: messageID)
            }
        let source = FileDownloads.Source(chatID: message.chatId, messageID: messageID)
        let task = Task { [weak self] in
            // Shared media's fetch is userInitiated: the file joins the download list.
            _ = await FileDownloads.add(fileID: fileID, source: source, client: client)
            let downloaded = try? await client.downloadFile(
                fileId: fileID, limit: 0, offset: 0, priority: 32, synchronous: true,
            )
            guard let self, !Task.isCancelled, sharedItemDownload?.messageID == messageID else { return }
            cancelSharedItemDownload(cancelInTDLib: false)
            guard let downloaded, downloaded.local.isDownloadingCompleted, contextIsCurrent,
                  navigationController?.topViewController === self, presentedViewController == nil else { return }
            finishOpening(path: downloaded.local.path, of: message, isAudio: isAudio, duration: duration)
        }
        sharedItemDownload = (messageID, fileID, task, updates)
    }

    private func finishOpening(path: String, of message: Message, isAudio: Bool, duration: Int) {
        if case .messageVideoNote(let value) = message.content {
            playSharedVideoNote(path: path, of: message, content: value)
            return
        }
        if isAudio {
            playSharedAudio(path: path, of: message, duration: duration)
            return
        }
        // The chat opens a document the same way (`MessageContentAction.openDocument`).
        let activity = UIActivityViewController(activityItems: [URL(fileURLWithPath: path)], applicationActivities: nil)
        activity.popoverPresentationController?.sourceView = view
        activity.popoverPresentationController?.sourceRect = CGRect(
            x: view.bounds.midX,
            y: view.bounds.midY,
            width: 1,
            height: 1,
        )
        present(activity, animated: true)
    }

    /// PeerInfoScreen plays a track or a voice message in its chat's playlist (openChatMessage's `.messages`
    /// location with the music or voice tag): a track names its title and performer and plays on through the chat's
    /// tracks, with the lock screen's previous and next; a voice message names its sender over "Voice Message" or the
    /// group, and an incoming one is marked listened as PeerMessagesMediaPlaylist's onItemPlaybackStarted does.
    private func playSharedAudio(path: String, of message: Message, duration: Int) {
        let isMusic =
            if case .messageAudio = message.content {
                true
            } else {
                false
            }
        let item = Media.NowPlaying(
            accountID: accountID,
            chatID: message.chatId,
            messageID: message.id,
            isMusic: isMusic,
        )
        let startsItem = Media.shared.nowPlaying != item
        Media.shared.toggle(with: path, duration: duration, item: item)
        switch message.content {
        case .messageAudio(let value):
            Media.shared.setDisplay(.music(value.audio, item: item))
        case .messageVoiceNote(let value):
            let client = client
            let subtitle = voicePlaybackSubtitle()
            let fallbackTitle = customChat.displayTitle
            Task {
                let title = await Self.voiceSenderTitle(of: message, client: client) ?? fallbackTitle
                Media.shared.setDisplay(Media.NowPlayingDisplay(item: item, title: title, subtitle: subtitle))
                guard startsItem, !message.isOutgoing, !value.isListened else { return }
                _ = try? await client.openMessageContent(chatId: message.chatId, messageId: message.id)
            }
        default:
            break
        }
    }

    /// PeerInfoScreen plays a round video through the voice playlist (openChatMessage's .voiceOrInstantVideo tag);
    /// with no bubble on screen it shows in the floating circle (OverlayInstantVideoNode), and an incoming one is
    /// marked viewed as PeerMessagesMediaPlaylist's onItemPlaybackStarted does. A second tap pauses or resumes it.
    private func playSharedVideoNote(path: String, of message: Message, content: MessageVideoNote) {
        guard contextIsCurrent,
              let backend = VideoNotePlaybackBackend.captured(client: client, context: mediaPlaybackContext)
        else { return }
        let item = VideoNotePlaybackView.PlaylistItem(
            source: backend.source, chatID: message.chatId, messageID: message.id,
        )
        let player = FloatingVideoNotePlayer.shared
        if player.holds(item) {
            player.togglePlayback()
            return
        }
        let videoNote = content.videoNote
        let thumbnail = videoNote.thumbnail.flatMap { thumbnail in
            thumbnail.file.local.isDownloadingCompleted ? UIImage(contentsOfFile: thumbnail.file.local.path) : nil
        } ?? videoNote.minithumbnail.flatMap { UIImage(data: $0.data) }
        backend.takePlayback()
        player.adopt(.init(
            item: item,
            url: URL(filePath: path),
            time: 0,
            duration: Double(videoNote.duration),
            thumbnail: thumbnail,
            backend: backend,
        ))
        guard !message.isOutgoing, !content.isViewed else { return }
        let client = client
        Task { _ = try? await client.openMessageContent(chatId: message.chatId, messageId: message.id) }
    }

    /// "Voice Message" in private chats and channels; a group's title in groups, as the chat's playback header has it.
    private func voicePlaybackSubtitle() -> String {
        switch customChat.chat.type {
        case .chatTypeBasicGroup:
            customChat.displayTitle
        case .chatTypeSupergroup(let supergroup) where !supergroup.isChannel:
            customChat.displayTitle
        default:
            L10n.telegram("MusicPlayer.VoiceNote")
        }
    }

    private func cancelSharedItemDownload(cancelInTDLib: Bool) {
        guard let download = sharedItemDownload else { return }
        sharedItemDownload = nil
        download.task.cancel()
        download.updates?.cancel()
        setSharedItemProgress(nil, for: download.messageID)
        guard cancelInTDLib else { return }
        let client = client
        Task {
            _ = try? await client.cancelDownloadFile(fileId: download.fileID, onlyIfPending: false)
            // A cancelled download leaves the download list, as Telegram's cancelInteractiveFetch does.
            _ = try? await client.send(TDNativeRequests.removeFileFromDownloads(
                fileId: download.fileID,
                deleteFromCache: false,
            ))
        }
    }

    /// Redraws one row once a sender it names is known.
    private func reconfigureSharedItem(_ id: Int64) {
        guard isViewLoaded else { return }
        var snapshot = dataSource.snapshot()
        guard snapshot.itemIdentifiers.contains(id) else { return }
        snapshot.reconfigureItems([id])
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func setSharedItemProgress(_ progress: Float?, for messageID: Int64) {
        sharedItemProgress[messageID] = progress
        guard isViewLoaded, let path = dataSource.indexPath(for: messageID) else { return }
        let cell = collectionView.cellForItem(at: path)
        (cell as? SharedMediaRowCell)?.setDownloadProgress(progress)
        (cell as? SharedFileRowCell)?.setDownloadProgress(progress)
        (cell as? SharedAudioRowCell)?.setDownloadProgress(progress)
    }

    private func open(_ link: SharedLink) {
        guard contextIsCurrent else { return }
        // A link hidden behind other text asks first, as Telegram's concealed links do.
        guard link.isConcealed else {
            TelegramLinkRouter.shared.open(link.url, from: self)
            return
        }
        let alert = UIAlertController(
            title: L10n.telegram("OpenLinkConfirmation.Title"), message: link.url.absoluteString,
            preferredStyle: .alert,
        )
        alert.addAction(UIAlertAction(title: L10n.telegram("Common.Cancel"), style: .cancel))
        alert
            .addAction(UIAlertAction(
                title: L10n.telegram("OpenLinkConfirmation.Open"),
                style: .default,
            ) { [weak self] _ in
                TelegramLinkRouter.shared.open(link.url, from: self)
            })
        present(alert, animated: true)
    }

    /// PeerInfoScreenNode.joinChannel: joinChat, then "You joined channel …".
    private func joinSimilarChannel(_ chat: CustomChat) {
        let client = client
        let chatID = chat.id
        let title = chat.chat.title
        Task { [weak self] in
            do {
                _ = try await client.joinChat(chatId: chatID)
            } catch {
                if self?.contextIsCurrent == true { self?.presentChatListActionFailure() }
                return
            }
            guard let self, contextIsCurrent else { return }
            showInfoToast(L10n.telegram("Chat.SimilarChannels.JoinedChannel", title).withoutTelegramMarkup)
        }
    }

    /// Telegram's list items keep View in Chat in their context menu.
    @objc private func sharedRowLongPressed(_ gesture: UILongPressGestureRecognizer) {
        if currentSharedTab.isStories {
            guard gesture.state == .began, contextIsCurrent, selectedPostIDs == nil, !isReorderingPosts,
                  let path = collectionView.indexPathForItem(at: gesture.location(in: collectionView)),
                  let id = dataSource.itemIdentifier(for: path), let story = postsByID[id],
                  let cell = collectionView.cellForItem(at: path) else { return }
            let actions = postMenuActions(story)
            guard !actions.isEmpty else { return }
            presentTelegramContextMenu(sourceView: cell, actions: actions, tracking: gesture)
            return
        }
        if currentSharedTab == .gifts {
            guard gesture.state == .began, contextIsCurrent, !isReorderingGifts,
                  let path = collectionView.indexPathForItem(at: gesture.location(in: collectionView)),
                  let id = dataSource.itemIdentifier(for: path),
                  let actions = giftsPane?.menuActions(
                      for: id, canManage: isMyProfile, isPremium: customChat.user?.isPremium == true, host: self,
                  ), !actions.isEmpty,
                  let cell = collectionView.cellForItem(at: path) else { return }
            presentTelegramContextMenu(sourceView: cell, actions: actions, tracking: gesture)
            return
        }
        if currentSharedTab.isSimilar {
            // paneContainerNode.openPeerContextAction: the chat's preview with Open, and Join for a recommended
            // channel the account isn't in.
            guard gesture.state == .began, contextIsCurrent,
                  let path = collectionView.indexPathForItem(at: gesture.location(in: collectionView)),
                  let id = dataSource.itemIdentifier(for: path), let chat = similarByID[id],
                  let cell = collectionView.cellForItem(at: path) else { return }
            var actions = [TelegramContextMenuAction(
                title: L10n.telegram("Conversation.LinkDialogOpen"),
                image: UIImage(systemName: "arrow.up.left.and.arrow.down.right"),
            ) { NavigationStorage.shared.push(.customChat(chat)) }]
            if currentSharedTab == .similarChannels, case .supergroup(let group) = chat.type,
               case .chatMemberStatusLeft = group.status
            {
                actions.append(TelegramContextMenuAction(
                    title: L10n.telegram("Chat.SimilarChannels.Join"), image: UIImage(systemName: "plus"),
                ) { [weak self] in self?.joinSimilarChannel(chat) })
            }
            presentTelegramContextMenu(
                sourceView: cell,
                actions: actions,
                tracking: gesture,
                presentationStyle: .chatPreview,
                previewController: ChatViewController(customChat: chat, presentationMode: .contextPreview),
            )
            return
        }
        if currentSharedTab == .savedChats {
            guard gesture.state == .began, contextIsCurrent,
                  let path = collectionView.indexPathForItem(at: gesture.location(in: collectionView)),
                  let id = dataSource.itemIdentifier(for: path),
                  let savedChatsPane, case let actions = savedChatsPane.menuActions(for: id, host: self),
                  !actions.isEmpty, let cell = collectionView.cellForItem(at: path) else { return }
            // chatContextMenu: the sublist's preview over its items.
            presentTelegramContextMenu(
                sourceView: cell,
                actions: actions,
                tracking: gesture,
                presentationStyle: .chatPreview,
                previewController: savedChatsPane.previewController(for: id),
            )
            return
        }
        if currentSharedTab == .members {
            // PeerInfoScreenNode.openMemberContextMenu.
            guard gesture.state == .began, contextIsCurrent,
                  let path = collectionView.indexPathForItem(at: gesture.location(in: collectionView)),
                  let id = dataSource.itemIdentifier(for: path),
                  let actions = membersPane?.menuActions(for: id), !actions.isEmpty,
                  let cell = collectionView.cellForItem(at: path) else { return }
            presentTelegramContextMenu(sourceView: cell, actions: actions, tracking: gesture)
            return
        }
        guard gesture.state == .began, currentSharedTab.filter != nil, contextIsCurrent, selectedMessageIDs == nil,
              let path = collectionView.indexPathForItem(at: gesture.location(in: collectionView)),
              let id = dataSource.itemIdentifier(for: path), let message = messagesByID[id],
              sharedMessageRefresh?.allows(id) == true,
              let cell = collectionView.cellForItem(at: path) else { return }
        // PeerInfoScreen's shared media menu waits for chatAvailableMessageActions, here the message's properties.
        let client = client
        Task { [weak self, weak cell] in
            let properties = try? await client.getMessageProperties(chatId: message.chatId, messageId: message.id)
            guard let self, let cell, contextIsCurrent, sharedMessageRefresh?.allows(id) == true else { return }
            presentTelegramContextMenu(sourceView: cell, actions: sharedItemActions(message, properties: properties))
        }
    }

    /// PeerInfoScreen's shared media item menu: View in Chat, Forward unless the content is protected, and Delete
    /// with presentDeleteMessageOptions' choices as its submenu.
    private func sharedItemActions(_ message: Message, properties: MessageProperties?) -> [TelegramContextMenuAction] {
        let id = message.id
        var actions = [TelegramContextMenuAction(
            title: L10n.telegram("SharedMedia.ViewInChat"),
            image: UIImage(systemName: "bubble.left"),
        ) { [weak self] in
            guard let self, contextIsCurrent, sharedMessageRefresh?.allows(id) == true else { return }
            onOpenMessage?(id)
        }]
        if properties?.canBeForwarded == true, !customChat.chat.hasProtectedContent {
            actions.append(TelegramContextMenuAction(
                title: L10n.telegram("Conversation.ContextMenuForward"),
                image: UIImage(systemName: "arrowshape.turn.up.right"),
            ) { [weak self] in self?.forwardSharedMessages([id]) })
        }
        var deleteOptions = [TelegramContextMenuAction]()
        if properties?.canBeDeletedForAllUsers == true {
            let title =
                switch customChat.type {
                case .bot(let user),
                     .user(let user): L10n.telegram("Conversation.DeleteMessagesFor", user.compactDisplayTitle)
                case .group,
                     .supergroup: L10n.telegram("Conversation.DeleteMessagesForEveryone")
                }
            deleteOptions.append(TelegramContextMenuAction(title: title, isDestructive: true) { [weak self] in
                self?.deleteSharedMessages([id], revoke: true)
            })
        }
        if properties?.canBeDeletedOnlyForSelf == true {
            let title = L10n.telegram(isSavedMessagesProfile
                ? "Chat.ConfirmationDeleteFromSavedMessages"
                : "Conversation.DeleteMessagesForMe")
            deleteOptions.append(TelegramContextMenuAction(title: title, isDestructive: true) { [weak self] in
                self?.deleteSharedMessages([id], revoke: false)
            })
        }
        if !deleteOptions.isEmpty {
            actions.append(TelegramContextMenuAction(
                title: L10n.telegram("Conversation.ContextMenuDelete"),
                image: UIImage(systemName: "trash"),
                isDestructive: true,
                children: deleteOptions,
            ))
        }
        var select = TelegramContextMenuAction(
            title: L10n.telegram("Conversation.ContextMenuSelect"),
            image: UIImage(systemName: "checkmark.circle"),
        ) { [weak self] in self?.setMessageSelection([id]) }
        select.startsNewSection = true
        actions.append(select)
        return actions
    }

    /// PeerInfoScreen's message selection: a check on each item, Cancel in the bar and PeerInfoSelectionPanelNode's
    /// Forward and Delete at the bottom. Nil ends it.
    private func setMessageSelection(_ ids: Set<Int64>?) {
        selectedMessageIDs = ids
        if ids != nil, messageSelectionToolbar == nil {
            let toolbar = StickerSelectionToolbar(titles: [
                L10n.telegram("Conversation.ContextMenuForward"),
                L10n.telegram("Conversation.ContextMenuShare"),
                L10n.telegram("Conversation.ContextMenuDelete"),
            ])
            toolbar.archiveButton.addAction(UIAction { [weak self, weak toolbar] _ in
                guard let self, let ids = selectedMessageIDs, let source = toolbar?.archiveButton else { return }
                shareSharedMessages(sortedIDs(ids), from: source)
            }, for: .touchUpInside)
            toolbar.deleteButton.addAction(UIAction { [weak self] _ in
                guard let self, let ids = selectedMessageIDs else { return }
                forwardSharedMessages(sortedIDs(ids))
            }, for: .touchUpInside)
            toolbar.shareButton.addAction(
                UIAction { [weak self] _ in self?.confirmDeleteSelectedMessages() },
                for: .touchUpInside,
            )
            toolbar.shareButton.setTitleColor(.systemRed, for: .normal)
            toolbar.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(toolbar)
            NSLayoutConstraint.activate([
                toolbar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                toolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                toolbar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                toolbar.topAnchor.constraint(
                    equalTo: view.safeAreaLayoutGuide.bottomAnchor,
                    constant: -StickerSelectionToolbar.contentHeight,
                ),
            ])
            messageSelectionToolbar = toolbar
            additionalSafeAreaInsets.bottom += StickerSelectionToolbar.contentHeight
            navigationItem.rightBarButtonItem = UIBarButtonItem(
                title: L10n.telegram("Common.Cancel"),
                primaryAction: UIAction { [weak self] _ in self?.setMessageSelection(nil) },
            )
        } else if ids == nil, let toolbar = messageSelectionToolbar {
            messageSelectionToolbar = nil
            additionalSafeAreaInsets.bottom -= StickerSelectionToolbar.contentHeight
            toolbar.removeFromSuperview()
            updateActionAvailability()
        }
        updateMessageSelection()
    }

    private func updateMessageSelection() {
        messageSelectionToolbar?.update(hasSelection: !(selectedMessageIDs ?? []).isEmpty)
        for cell in collectionView.visibleCells {
            guard let path = collectionView.indexPath(for: cell), let id = dataSource.itemIdentifier(for: path) else {
                continue
            }
            cell.setSharedSelectionMark(
                isSelecting: selectedMessageIDs != nil,
                isSelected: selectedMessageIDs?.contains(id) == true,
                isGrid: currentSharedTab.isGrid,
            )
        }
    }

    /// PeerInfoSelectionPanelNode's Share: the picked messages' files, downloaded as needed and copied under their
    /// names, or a link pane's addresses, in the system share sheet. Messages whose content may not be saved are
    /// left out.
    private func shareSharedMessages(_ ids: [Int64], from source: UIView) {
        let client = client
        let chatID = customChat.id
        let isLinks = currentSharedTab == .links
        let messages = ids.compactMap { messagesByID[$0] }
        Task { [weak self] in
            var items = [Any]()
            let directory = FileManager.default
                .temporaryDirectory
                .appendingPathComponent("bettertg-share-\(UUID().uuidString)", isDirectory: true)
            for message in messages {
                if isLinks {
                    items.append(contentsOf: Self.linkAddresses(in: message))
                    continue
                }
                let properties = try? await client.getMessageProperties(chatId: chatID, messageId: message.id)
                guard properties?.canBeSaved == true, properties?.hasProtectedContentByOtherUser != true,
                      let (file, name) = Self.shareableFile(of: message) else { continue }
                let downloaded = file.local.isDownloadingCompleted
                    ? file
                    : try? await client.downloadFile(
                        fileId: file.id,
                        limit: 0,
                        offset: 0,
                        priority: 16,
                        synchronous: true,
                    )
                guard let path = downloaded?.local.path, !path.isEmpty else { continue }
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let destination = directory.appendingPathComponent(name)
                try? FileManager.default.removeItem(at: destination)
                if (try? FileManager.default.copyItem(at: URL(filePath: path), to: destination)) != nil {
                    items.append(destination)
                }
            }
            guard let self, contextIsCurrent, !items.isEmpty, presentedViewController == nil else {
                try? FileManager.default.removeItem(at: directory)
                return
            }
            let activity = UIActivityViewController(activityItems: items, applicationActivities: nil)
            activity.popoverPresentationController?.sourceView = source
            activity.popoverPresentationController?.sourceRect = source.bounds
            activity.completionWithItemsHandler = { [weak self] _, completed, _, _ in
                try? FileManager.default.removeItem(at: directory)
                if completed { DispatchQueue.main.async { self?.setMessageSelection(nil) } }
            }
            present(activity, animated: true)
        }
    }

    /// The picked messages in the pane's order, oldest first, as a forward keeps them.
    private func sortedIDs(_ ids: Set<Int64>) -> [Int64] {
        ids.sorted()
    }

    /// presentDeleteMessageOptions for the picked messages: for everyone when all allow it, then for me.
    private func confirmDeleteSelectedMessages() {
        guard let ids = selectedMessageIDs, !ids.isEmpty else { return }
        let client = client
        let chatID = customChat.id
        Task { [weak self] in
            var forAll = true
            var forSelf = true
            for id in ids {
                let properties = try? await client.getMessageProperties(chatId: chatID, messageId: id)
                forAll = forAll && properties?.canBeDeletedForAllUsers == true
                forSelf = forSelf && properties?.canBeDeletedOnlyForSelf == true
            }
            guard let self, contextIsCurrent, forAll || forSelf else { return }
            let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
            if forAll {
                let title =
                    switch customChat.type {
                    case .bot(let user),
                         .user(let user): L10n.telegram("Conversation.DeleteMessagesFor", user.compactDisplayTitle)
                    case .group,
                         .supergroup: L10n.telegram("Conversation.DeleteMessagesForEveryone")
                    }
                sheet.addAction(UIAlertAction(title: title, style: .destructive) { [weak self] _ in
                    self?.deleteSharedMessages(Array(ids), revoke: true)
                    self?.setMessageSelection(nil)
                })
            }
            if forSelf {
                let title = L10n.telegram(isSavedMessagesProfile
                    ? "Chat.ConfirmationDeleteFromSavedMessages"
                    : "Conversation.DeleteMessagesForMe")
                sheet.addAction(UIAlertAction(title: title, style: .destructive) { [weak self] _ in
                    self?.deleteSharedMessages(Array(ids), revoke: false)
                    self?.setMessageSelection(nil)
                })
            }
            sheet.addAction(UIAlertAction(title: L10n.telegram("Common.Cancel"), style: .cancel))
            anchorPopover(of: sheet)
            present(sheet, animated: true)
        }
    }

    /// forwardMessages: the chat picker, then the chat with the messages waiting to be sent, as the gallery does.
    private func forwardSharedMessages(_ messageIDs: [Int64]) {
        guard contextIsCurrent, presentedViewController == nil,
              let request = try? MessageForwardRequest(sourceChatID: customChat.id, messageIDs: messageIDs)
        else { return }
        let client = client
        let accountID = accountID
        var seen = Set<Int64>()
        let seedChats = RootVM.shared.allFolders.flatMap(\.chats).map(\.chat).filter { seen.insert($0.id).inserted }
        let picker = ForwardMessagesViewController(
            request: request,
            client: client,
            accountID: accountID,
            seedChats: seedChats,
        )
        picker.onSelect = { [weak self] chat, topic, draft in
            self?.setMessageSelection(nil)
            self?.dismiss(animated: true) {
                guard TDLib.shared.activeAccountID == accountID,
                      TDLib.shared.activeClient.id == client.id else { return }
                // forwardMessages' peerSelected: Saved Messages takes the messages at once, from another chat.
                if chat.isSavedMessages, topic == nil, chat.id != self?.customChat.id, let self {
                    MessageForwardDelivery.toSavedMessages(
                        draft,
                        chat: chat,
                        client: client,
                        accountID: accountID,
                        host: self.view,
                        topInset: 8,
                        open: { NavigationStorage.shared.push(.customChat(chat)) },
                        onError: { [weak self] error in self?.presentForwardError(error) },
                    )
                    return
                }
                let destination = ChatLocation.current(
                    chatID: chat.id,
                    topic: topic.map { .messageTopicForum(MessageTopicForum(forumTopicId: $0.info.forumTopicId)) },
                    client: client,
                )
                ChatViewController.openForward(
                    draft,
                    in: chat,
                    topic: topic,
                    destination: destination,
                    navigationController: NavigationStorage.shared.activeNavigationController,
                )
            }
        }
        // forwardMessages' multiplePeersSelected: each chat gets the forward, and the toast names them.
        picker.onMultipleSelect = { [weak self] chats, comment, draft in
            guard let self, TDLib.shared.activeAccountID == accountID, TDLib.shared.activeClient.id == client.id
            else { return }
            setMessageSelection(nil)
            MessageForwardDelivery.toChats(
                draft,
                chats: chats,
                comment: comment,
                client: client,
                accountID: accountID,
                host: view,
                topInset: 8,
                openSavedMessages: { chat in NavigationStorage.shared.push(.customChat(chat)) },
                showToast: { [weak self] text in self?.showInfoToast(text.withoutTelegramMarkup) },
                onError: { [weak self] error in self?.presentForwardError(error) },
            )
        }
        let navigation = TelegramNavigationController(rootViewController: picker)
        navigation.modalPresentationStyle = .fullScreen
        present(navigation, animated: true)
    }

    private func presentForwardError(_ error: Error) {
        guard contextIsCurrent else { return }
        let alert = UIAlertController(
            title: L10n.betterTG("Chat.CantForward"),
            message: (error as? LocalizedError)?.errorDescription ?? L10n.betterTG("Chat.ForwardFailed"),
            preferredStyle: .alert,
        )
        alert.addAction(UIAlertAction(title: L10n.telegram("Common.OK"), style: .default))
        present(alert, animated: true)
    }

    /// deleteMessages; the pane drops them at once, and TDLib's update confirms it.
    private func deleteSharedMessages(_ messageIDs: [Int64], revoke: Bool) {
        let client = client
        let chatID = customChat.id
        Task { [weak self] in
            do {
                _ = try await client.deleteMessages(chatId: chatID, messageIds: messageIDs, revoke: revoke)
                guard let self, contextIsCurrent else { return }
                for id in messageIDs {
                    messagesByID[id] = nil
                }
                applySnapshot()
            } catch {
                self?.presentChatListActionFailure()
            }
        }
    }

    private func restoreViewportIfNeeded() {
        guard restoredSnapshotApplied, profileHeaderView.bounds.height > 0, let viewport = restoredViewport,
              viewport.restore(collectionView, indexPath: { dataSource.indexPath(for: $0) }) else { return }
        restoredViewport = nil
        sharedMessageRefresh?.start()
        if restoration?.shouldResumePage == true { loadMore() }
    }

    private func canRestoreClient(_ source: TdUpdateSource) -> Bool {
        canWaitForClientRestoration && restorationIdentity.accepts(
            source, current: TDLib.shared.activeUpdateSource, actorID: TDLib.shared.activeAccount?.userID,
        ) && RootVM.shared.activeAccountID == accountID && transitionCoordinator == nil
            && (!isViewLoaded || !collectionView.isDragging && !collectionView.isDecelerating)
    }

    private func restorationState() -> PeerProfileRestorationState? {
        guard let accountUserID else { return nil }
        let tab: SharedTab
        let viewport: PeerProfileViewport
        if isViewLoaded {
            tab = currentSharedTab
            viewport = restoredViewport ?? .capture(collectionView, messageID: { dataSource.itemIdentifier(for: $0) })
        } else if let restoration {
            // A covered replacement may never load its view before another client
            // epoch. Transfer accepted state, not an uninitialized collection offset.
            tab = restoration.tab
            viewport = restoredViewport ?? restoration.viewport
        } else { return nil }
        return PeerProfileRestorationState(
            source: restorationIdentity.origin, actorID: accountUserID, chatID: customChat.id, topic: topic,
            tab: tab, messages: sortedSharedMessages, cursor: oldestMessageID,
            hasMore: hasMore, total: sharedTotalMessageCount, error: historyError,
            resumePage: historyRequest.needsResume || restoredViewport != nil && restoration?.shouldResumePage == true,
            bio: currentBioText, details: currentDetailTexts,
            viewport: viewport,
        )
    }

    private func restorationHost(state: PeerProfileRestorationState, source: TdUpdateSource) -> ChatViewController? {
        guard let stack = navigationController?.viewControllers,
              let index = stack.firstIndex(where: { $0 === self }), index > 0,
              let chat = stack[index - 1] as? ChatViewController,
              chat.canRestoreProfile(state, source: source) else { return nil }
        return chat
    }

    private func prepareClientMetadata(_ source: TdUpdateSource) {
        let client = TDLib.shared.activeClient
        guard client.id == source.clientID else { return }
        let chatID = customChat.id
        metadataPreparation.request(source: source, fetch: {
            await RootVM.shared.getCustomChatForNavigation(from: chatID, client: client)
        }, accepts: { [weak self] in
            self?.restorationIdentity.accepts(
                source,
                current: TDLib.shared.activeUpdateSource,
                actorID: TDLib.shared.activeAccount?.userID,
            ) == true
                && self?.canWaitForClientRestoration == true
        }, completion: { [weak self] chat in
            guard let self else { return }
            guard let chat, chat.id == chatID else {
                navigationItem.prompt = L10n.betterTG("Profile.ReloadFailed")
                navigationItem.rightBarButtonItem = UIBarButtonItem(
                    title: L10n.telegram("ChatImportActivity.Retry"),
                    style: .plain,
                    target: self,
                    action: #selector(retryClientRestoration),
                )
                return
            }
            preparedMetadata = (source, chat)
            retryClientRestoration()
        })
    }

    @objc private func retryClientRestoration() {
        guard !clientOwnerRetired, canWaitForClientRestoration, !contextIsCurrent else { return }
        NavigationStorage.shared.retryClientRestoration()
    }

    /// PeerInfo.ReportProfilePhoto (or Video) over presentPeerReportOptions' reasons, for a photo the person set
    /// themselves; reportChatPhoto with Telegram's toast. Other asks for a description first.
    private func avatarReportActions() -> [TelegramContextMenuAction] {
        guard !isSelfProfile, let photo = customChat.chat.photo, !photo.isPersonal else { return [] }
        let chatID = customChat.chat.id
        let fileID = photo.big.id
        let reasons: [(String, TDNativeReportReason)] = [
            ("ReportPeer.ReasonSpam", .reportReasonSpam),
            ("ReportPeer.ReasonViolence", .reportReasonViolence),
            ("ReportPeer.ReasonPornography", .reportReasonPornography),
            ("ReportPeer.ReasonChildAbuse", .reportReasonChildAbuse),
            ("ReportPeer.ReasonCopyright", .reportReasonCopyright),
        ]
        var children = reasons.map { key, reason in
            TelegramContextMenuAction(title: L10n.telegram(key)) { [weak self] in
                self?.reportPhoto(chatID: chatID, fileID: fileID, reason: reason, text: "")
            }
        }
        children.append(TelegramContextMenuAction(title: L10n.telegram("ReportPeer.ReasonOther")) { [weak self] in
            guard let self else { return }
            let alert = UIAlertController(
                title: L10n.telegram("ReportPeer.ReasonOther.Title"), message: nil, preferredStyle: .alert,
            )
            alert.addTextField { $0.placeholder = L10n.telegram("ReportPeer.ReasonOther.Placeholder") }
            alert.addAction(UIAlertAction(title: L10n.telegram("Common.Cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: L10n.telegram("ReportPeer.ReasonOther.Send"), style: .default) {
                [weak self, weak alert] _ in
                let text = alert?.textFields?.first?.text ?? ""
                self?.reportPhoto(chatID: chatID, fileID: fileID, reason: .reportReasonCustom, text: text)
            })
            present(alert, animated: true)
        })
        return [TelegramContextMenuAction(
            title: L10n.telegram(photo.hasAnimation ? "PeerInfo.ReportProfileVideo" : "PeerInfo.ReportProfilePhoto"),
            image: UIImage(systemName: "exclamationmark.bubble"),
            children: children,
        )]
    }

    private func reportPhoto(chatID: Int64, fileID: Int, reason: TDNativeReportReason, text: String) {
        let client = client
        Task { [weak self] in
            do {
                _ = try await client.send(TDNativeRequests.reportChatPhoto(
                    chatId: chatID, fileId: fileID, reason: reason, text: text,
                ))
                self?.showInfoToast(L10n.telegram("Report.Succeed"))
            } catch {
                self?.presentChatListActionFailure()
            }
        }
    }

    private func configureHeader() {
        avatarSizeConstraints = [
            avatarView.widthAnchor.constraint(equalToConstant: 96),
            avatarView.heightAnchor.constraint(equalToConstant: 96),
        ]
        profileHeaderView.backgroundColor = .systemBackground
        let headerStack = UIStackView()
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        headerStack.axis = .vertical
        headerStack.alignment = .center
        headerStack.spacing = 7
        profileHeaderView.addSubview(headerStack)

        avatarView.translatesAutoresizingMaskIntoConstraints = false
        // displayAvatarContextMenu: someone else's own photo can be reported; nothing else holds on the avatar.
        avatarView.showsContextMenu = !isSelfProfile
        avatarView.contextMenuActions = { [weak self] in self?.avatarReportActions() ?? [] }
        avatarView.configure(
            file: displayedAvatarFile,
            minithumbnail: displayedAvatarMinithumbnail,
            placeholder: customChat.telegramAvatarPlaceholder,
            usesPeerPhotoForSavedMessages: isSelfProfile,
            accountID: accountID,
            accountUserID: accountUserID,
            client: client,
        )
        renderedAvatarItemID = displayedAvatarItemID
        renderedAvatarFileID = displayedAvatarFile?.id
        avatarView.layer.cornerRadius = 48
        avatarView.clipsToBounds = true
        avatarView.isAccessibilityElement = true
        avatarView.accessibilityLabel = L10n.betterTG("Accessibility.ProfilePhotoOf", profileTitle())
        avatarView.addGestureRecognizer(avatarTapGesture)
        headerStack.addArrangedSubview(avatarView)
        storyRingView.translatesAutoresizingMaskIntoConstraints = false
        profileHeaderView.addSubview(storyRingView)
        updateStoryRing()

        titleLabel.font = .preferredFont(forTextStyle: .title2)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 2
        titleLabel.setContentCompressionResistancePriority(.defaultHigh - 1, for: .horizontal)
        titleStatusView.isHidden = true
        titleBadgeView.contentMode = .center
        titleBadgeView.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleBadgeView.isHidden = true
        titleRow.axis = .horizontal
        titleRow.alignment = .center
        titleRow.spacing = 4
        titleRow.addArrangedSubview(titleLabel)
        titleRow.addArrangedSubview(titleStatusView)
        titleRow.addArrangedSubview(titleBadgeView)
        applyProfileTitle()
        headerStack.addArrangedSubview(titleRow)
        NSLayoutConstraint.activate([
            titleStatusView.widthAnchor.constraint(equalToConstant: titleStatusView.side),
            titleStatusView.heightAnchor.constraint(equalToConstant: titleStatusView.side),
            titleRow.widthAnchor.constraint(lessThanOrEqualTo: headerStack.widthAnchor),
        ])

        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .secondaryLabel
        statusLabel.textAlignment = .center
        statusLabel.text = initialStatus()
        statusLabel.isHidden = currentStatusText.isEmpty || isAvatarExpanded
        headerStack.addArrangedSubview(statusLabel)

        bioLabel.font = .preferredFont(forTextStyle: .body)
        bioLabel.adjustsFontForContentSizeCategory = true
        bioLabel.textAlignment = .center
        bioLabel.numberOfLines = 3
        bioLabel.isHidden = true
        headerStack.addArrangedSubview(bioLabel)
        headerStack.addArrangedSubview(openAppButton)
        headerStack.setCustomSpacing(12, after: openAppButton)

        detailsLabel.font = .preferredFont(forTextStyle: .footnote)
        detailsLabel.adjustsFontForContentSizeCategory = true
        detailsLabel.textColor = .secondaryLabel
        detailsLabel.textAlignment = .center
        detailsLabel.numberOfLines = 3
        detailsLabel.isHidden = true
        // PeerInfoScreenOpenBio, OpenUsername and OpenPhone: a tap on the bio or on a username or the phone number in
        // the details line opens its menu.
        for label in [bioLabel, detailsLabel] {
            label.isUserInteractionEnabled = true
            label.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(infoTapped(_:))))
        }
        headerStack.addArrangedSubview(detailsLabel)
        for label in [statusLabel, bioLabel, detailsLabel] {
            label.widthAnchor.constraint(equalTo: headerStack.widthAnchor).isActive = true
        }

        actionStack.axis = .horizontal
        actionStack.distribution = .fillEqually
        actionStack.spacing = 10
        actionStack.addArrangedSubview(messageActionButton)
        actionStack.addArrangedSubview(searchActionButton)
        headerStack.addArrangedSubview(actionStack)

        actionStack.addArrangedSubview(membersActionButton)
        actionStack.addArrangedSubview(administratorsActionButton)
        actionStack.addArrangedSubview(moreActionButton)
        updateActionAvailability()

        unofficialWarningView.isHidden = true
        headerStack.setCustomSpacing(20, after: actionStack)
        musicStripView.isHidden = true
        musicStripView.addTarget(self, action: #selector(musicStripPressed), for: .touchUpInside)
        headerStack.addArrangedSubview(musicStripView)
        headerStack.setCustomSpacing(16, after: musicStripView)
        headerStack.addArrangedSubview(unofficialWarningView)
        unofficialWarningView.widthAnchor.constraint(equalTo: headerStack.widthAnchor).isActive = true
        headerStack.setCustomSpacing(20, after: unofficialWarningView)
        personalChannelView.isHidden = true
        personalChannelView.onOpen = { [weak self] in self?.openPersonalChannel() }
        headerStack.addArrangedSubview(personalChannelView)
        personalChannelView.widthAnchor.constraint(equalTo: headerStack.widthAnchor).isActive = true
        infoCardView.isHidden = true
        infoCardView.onOpenAddress = { [weak self] in self?.openBusinessLocation() }
        infoCardView.onMenu = { [weak self] row, view in self?.openInfoRowMenu(row, from: view) }
        infoCardView.onAction = { [weak self] row in
            switch row {
            case .disclosure: self?.openSecretChatKey()
            case .action("block", _, _): self?.confirmBlock()
            case .action("unblock", _, _): self?.confirmUnblock()
            case .action("reportBot", _, _): self?.reportBot()
            case .action("addBotToChat", _, _): self?.addBotToChat()
            default: self?.presentAddContact()
            }
        }
        headerStack.setCustomSpacing(20, after: personalChannelView)
        headerStack.addArrangedSubview(infoCardView)
        infoFooterLabel.font = .preferredFont(forTextStyle: .footnote)
        infoFooterLabel.adjustsFontForContentSizeCategory = true
        infoFooterLabel.textColor = .secondaryLabel
        infoFooterLabel.numberOfLines = 0
        infoFooterLabel.isHidden = true
        headerStack.setCustomSpacing(6, after: infoCardView)
        headerStack.addArrangedSubview(infoFooterLabel)
        infoFooterLabel.widthAnchor.constraint(equalTo: headerStack.widthAnchor, constant: -32).isActive = true
        infoCardView.widthAnchor.constraint(equalTo: headerStack.widthAnchor).isActive = true
        headerStack.setCustomSpacing(20, after: infoFooterLabel)
        communityView.isHidden = true
        communityView.addAction(UIAction { [weak self] _ in
            guard let self, communityID != 0 else { return }
            navigationController?.pushViewController(CommunityViewController(communityID: communityID), animated: true)
        }, for: .touchUpInside)
        headerStack.addArrangedSubview(communityView)
        communityView.widthAnchor.constraint(equalTo: headerStack.widthAnchor).isActive = true
        headerStack.setCustomSpacing(20, after: communityView)
        shortMembersView.isHidden = true
        shortMembersView.onOpen = { [weak self] id in self?.membersPane?.open(id) }
        shortMembersView.onMenu = { [weak self] id, view, gesture in
            // PeerInfoScreenNode.openMemberContextMenu.
            guard let self, contextIsCurrent, let actions = membersPane?.menuActions(for: id), !actions.isEmpty
            else { return }
            presentTelegramContextMenu(sourceView: view, actions: actions, tracking: gesture)
        }
        headerStack.addArrangedSubview(shortMembersView)
        shortMembersView.widthAnchor.constraint(equalTo: headerStack.widthAnchor).isActive = true

        if let tab = restoration?.tab { selectedSharedTab = tab }
        sharedTabs.translatesAutoresizingMaskIntoConstraints = false
        // Until the counts arrive only a restored pane shows, as Telegram shows no panes before it knows them.
        sharedTabs.configure(
            items: restoration == nil ? [] : [.init(id: selectedSharedTab.rawValue, title: selectedSharedTab.title)],
            selectedID: selectedSharedTab.rawValue,
        )
        sharedTabs.alpha = restoration == nil ? 0 : 1
        sharedTabsHeightConstraint = sharedTabs.heightAnchor.constraint(equalToConstant: 58)
        sharedTabs.stickerClient = client
        sharedTabs.onSelection = { [weak self] id in
            guard let self, let tab = SharedTab(rawValue: id), tab != selectedSharedTab else { return }
            sharedTabChosenByUser = true
            selectedSharedTab = tab
            tabChanged()
        }
        profileHeaderView.addSubview(sharedTabs)
        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: profileHeaderView.topAnchor, constant: 12),
            headerStack.leadingAnchor.constraint(equalTo: profileHeaderView.leadingAnchor, constant: 20),
            headerStack.trailingAnchor.constraint(equalTo: profileHeaderView.trailingAnchor, constant: -20),
            avatarSizeConstraints[0],
            avatarSizeConstraints[1],
            storyRingView.centerXAnchor.constraint(equalTo: avatarView.centerXAnchor),
            storyRingView.centerYAnchor.constraint(equalTo: avatarView.centerYAnchor),
            storyRingView.widthAnchor.constraint(equalTo: avatarView.widthAnchor),
            storyRingView.heightAnchor.constraint(equalTo: avatarView.heightAnchor),
            openAppButton.widthAnchor.constraint(equalTo: headerStack.widthAnchor),
            openAppButton.heightAnchor.constraint(equalToConstant: 52),
            actionStack.widthAnchor.constraint(equalTo: headerStack.widthAnchor),
            {
                // Below the stack's hiding constraint, which collapses an empty row.
                let height = actionStack.heightAnchor.constraint(greaterThanOrEqualToConstant: 48)
                height.priority = .required - 1
                return height
            }(),
            sharedTabs.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 12),
            sharedTabs.leadingAnchor.constraint(equalTo: profileHeaderView.leadingAnchor),
            sharedTabs.trailingAnchor.constraint(equalTo: profileHeaderView.trailingAnchor),
            sharedTabsHeightConstraint,
            sharedTabs.bottomAnchor.constraint(equalTo: profileHeaderView.bottomAnchor, constant: -8),
        ])
    }

    /// Telegram 13's PeerInfoHeaderButtonNode without a profile colour: the list's block background, 16 pt corners, the
    /// accent icon and an 11 pt lowercased title.
    /// PeerInfoHeaderNode's collapse: the photo shrinks to half and fades as it goes under the bar, and once the name
    /// has gone under it the bar shows the name and the status.
    private func updateHeaderCollapse() {
        guard isViewLoaded, collectionView.window != nil else { return }
        let barBottom = collectionView.frame.minY
        let avatarFrame = avatarView.convert(avatarView.bounds, to: view)
        let progress = avatarFrame.height > 0
            ? min(1, max(0, (barBottom - avatarFrame.minY) / avatarFrame.height))
            : 0
        // A pull grows the photo toward its expansion, up to 40% at the threshold where a release opens it.
        let pull = -(collectionView.contentOffset.y + collectionView.adjustedContentInset.top)
        let growth = !isAvatarExpanded && avatarGalleryIsAvailable && storyRingView.style == nil
            ? min(1, max(0, pull / Self.avatarExpandPullDistance)) * 0.4
            : 0
        let scale = (1 - progress * 0.5) * (1 + growth)
        if headerCollapseScale != scale {
            headerCollapseScale = scale
            applyAvatarTransform()
        }
        avatarView.alpha = 1 - progress
        storyRingView.alpha = 1 - progress
        // The name shrinks toward the bar title's size over the 48 pt before the bar, then crossfades into the bar
        // while it passes under its bottom edge. The frame is measured without the shrink, which scales about the
        // centre.
        let titleCenter = titleRow.superview?.convert(titleRow.center, to: view) ?? .zero
        let titleHeight = titleRow.bounds.height
        let titleTop = titleCenter.y - titleHeight / 2
        let titleProgress = titleHeight > 0 ? min(1, max(0, (barBottom - titleTop) / titleHeight)) : 0
        let approach = min(1, max(0, (barBottom + 48 - titleTop) / 48))
        let barTitleSize = UIFont.preferredFont(forTextStyle: .headline).pointSize
        let shrink = 1 - approach * (1 - barTitleSize / max(1, titleLabel.font.pointSize))
        let titleTransform = CGAffineTransform(scaleX: shrink, y: shrink)
        if titleRow.transform != titleTransform { titleRow.transform = titleTransform }
        titleRow.alpha = 1 - titleProgress
        let statusFrame = statusLabel.convert(statusLabel.bounds, to: view)
        statusLabel.alpha = statusFrame.height > 0
            ? 1 - min(1, max(0, (barBottom - statusFrame.minY) / statusFrame.height))
            : 1
        let title = profileTitle()
        let subtitle = statusLabel.isHidden ? nil : statusLabel.text
        if navigationItem.title != title { navigationItem.title = title }
        if navigationItem.subtitle != subtitle { navigationItem.subtitle = subtitle }
        view.subviews.lazy.compactMap { $0 as? TelegramClassicNavigationChrome }.first?.titleAlpha = titleProgress
    }

    /// PeerInfoCoverComponent behind the header down to the buttons, from 1000 pt above it so a pull keeps it.
    private func layoutProfileCover() {
        guard !profileCoverView.isHidden else { return }
        profileHeaderView.layoutIfNeeded()
        let header = profileHeaderView.frame
        // Down past the lowest of the title, status, bio, Open App, details and buttons that shows.
        let anchor = [actionStack, detailsLabel, openAppButton, bioLabel, statusLabel]
            .first { !$0.isHidden } ?? titleRow
        let bottom = anchor.convert(anchor.bounds, to: collectionView).maxY + 16
        let top = header.minY - 1000
        profileCoverView.frame = CGRect(x: 0, y: top, width: collectionView.bounds.width, height: max(0, bottom - top))
        profileCoverView.gradientHeight = bottom - header.minY + view.safeAreaInsets.top
        updateProfileCoverTopFill()
    }

    /// The bar's strip keeps the cover's top colour while the cover reaches the list's top edge and fades over the
    /// last 24 pt as it scrolls away, where the bar's own background shows.
    private func updateProfileCoverTopFill() {
        let chrome = view.subviews.lazy.compactMap { $0 as? TelegramClassicNavigationChrome }.first
        // PeerInfoHeaderNode over an expanded photo: the bar is clear while the photo reaches the top, and its title
        // and
        // buttons white over it.
        if isAvatarExpanded {
            let photo = expandedPhotoContainer.convert(expandedPhotoContainer.bounds, to: view)
            let clear = photo.minY <= 0 && photo.maxY > collectionView.frame.minY
            profileCoverTopFill.isHidden = true
            chrome?.backgroundAlpha = clear ? 0 : 1
            chrome?.titleColorOverride = clear ? .white : nil
            // White only where every button lies over the photo: beside the Duo's strip the column stands past it.
            let overPhoto = chrome?.glassPlatters
                .filter { !$0.isHidden && $0.window != nil }
                .allSatisfy { photo.contains($0.convert($0.bounds, to: view)) } ?? false
            chrome?.buttonTintOverride = clear && overPhoto ? .white : nil
            return
        }
        guard !profileCoverView.isHidden else {
            profileCoverTopFill.isHidden = true
            chrome?.backgroundAlpha = 1
            chrome?.titleColorOverride = nil
            chrome?.buttonTintOverride = nil
            return
        }
        let remaining = profileCoverView.frame.maxY - collectionView.contentOffset.y
        let fill = min(1, max(0, remaining / 24))
        profileCoverTopFill.isHidden = fill == 0
        profileCoverTopFill.alpha = fill
        chrome?.backgroundAlpha = 1 - fill
        chrome?.titleColorOverride = fill > 0.5 ? .white : nil
        // The buttons stay white only while the cover is behind all of them: beside the Duo's strip the column puts
        // them lower than the bar.
        let coverBottom = profileCoverView.convert(profileCoverView.bounds, to: view).maxY
        let buttonsBottom = chrome?.glassPlatters
            .filter { !$0.isHidden && $0.window != nil }
            .map { $0.convert($0.bounds, to: view).maxY }
            .max() ?? 0
        chrome?.buttonTintOverride = fill > 0.5 && coverBottom >= buttonsBottom ? .white : nil
    }

    /// PeerInfoHeaderNode over a profile colour: white title and secondary text, and the buttons on translucent white
    /// (translucent black in the dark theme) in place of the list's blocks.
    private func applyProfileColor() {
        let colors = profileAccentColorID >= 0
            ? AvatarColorPalette.shared.profileColors(id: profileAccentColorID)?.background ?? []
            : []
        let hasCover = !colors.isEmpty
        profileCoverView.isHidden = !hasCover
        if hasCover {
            let main = colors[0].resolvedColor(with: traitCollection)
            let secondary = (colors[safe: 1] ?? colors[0]).resolvedColor(with: traitCollection)
            profileCoverView.configure(main: main, secondary: secondary)
            profileCoverTopFill.backgroundColor = secondary
        }
        profileHeaderView.backgroundColor = hasCover ? .clear : .systemBackground
        titleLabel.textColor = hasCover ? .white : .label
        let secondaryText = UIColor.white.withAlphaComponent(0.75)
        statusLabel.textColor = hasCover ? secondaryText : currentStatusIsOnline ? .systemGreen : .secondaryLabel
        bioLabel.textColor = hasCover ? .white : .label
        detailsLabel.textColor = hasCover ? secondaryText : .secondaryLabel
        let buttonBackground = UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 0, alpha: 0.25)
            : UIColor(white: 1, alpha: 0.25)
        }
        for case let button as UIButton in actionStack.arrangedSubviews {
            button.configuration?.baseBackgroundColor = hasCover ? buttonBackground : .secondarySystemGroupedBackground
            button.configuration?.baseForegroundColor = hasCover ? .white : .tintColor
        }
        layoutProfileCover()
    }

    private func profileButton(title: String, symbol: String, action: Selector) -> UIButton {
        var configuration = UIButton.Configuration.filled()
        configuration.baseBackgroundColor = .secondarySystemGroupedBackground
        configuration.baseForegroundColor = .tintColor
        configuration.background.cornerRadius = 16
        configuration.cornerStyle = .fixed
        configuration.title = title.lowercased()
        configuration.image = UIImage(systemName: symbol)
        configuration.imagePlacement = .top
        configuration.imagePadding = 4
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .systemFont(ofSize: 11)
            return outgoing
        }
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 2, bottom: 8, trailing: 2)
        let button = UIButton(configuration: configuration)
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }

    private func configureCollectionView() {
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .systemBackground
        collectionView.delegate = self
        collectionView.addGestureRecognizer(UILongPressGestureRecognizer(
            target: self, action: #selector(sharedRowLongPressed(_:)),
        ))
        collectionView.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(mediaPinched(_:))))
        collectionView.addGestureRecognizer(reorderGesture)
        collectionView.alwaysBounceVertical = true
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.register(
            SharedMediaGridCell.self,
            forCellWithReuseIdentifier: SharedMediaGridCell.reuseIdentifier,
        )
        collectionView.register(SharedMediaRowCell.self, forCellWithReuseIdentifier: SharedMediaRowCell.reuseIdentifier)
        collectionView.register(SharedLinkRowCell.self, forCellWithReuseIdentifier: SharedLinkRowCell.reuseIdentifier)
        collectionView.register(SharedFileRowCell.self, forCellWithReuseIdentifier: SharedFileRowCell.reuseIdentifier)
        collectionView.register(SharedAudioRowCell.self, forCellWithReuseIdentifier: SharedAudioRowCell.reuseIdentifier)
        collectionView.register(
            SharedMediaPendingCell.self,
            forCellWithReuseIdentifier: SharedMediaPendingCell.reuseIdentifier,
        )
        collectionView.register(
            SharedGroupRowCell.self,
            forCellWithReuseIdentifier: SharedGroupRowCell.reuseIdentifier,
        )
        collectionView.register(SavedChatRowCell.self, forCellWithReuseIdentifier: SavedChatRowCell.reuseIdentifier)
        collectionView.register(
            ProfileStoryGridCell.self,
            forCellWithReuseIdentifier: ProfileStoryGridCell.reuseIdentifier,
        )
        collectionView.register(ProfileGiftCell.self, forCellWithReuseIdentifier: ProfileGiftCell.reuseIdentifier)
        collectionView.register(
            StoryAlbumTabsView.self,
            forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
            withReuseIdentifier: StoryAlbumTabsView.reuseIdentifier,
        )
        collectionView.register(
            SharedMemberRowCell.self,
            forCellWithReuseIdentifier: SharedMemberRowCell.reuseIdentifier,
        )
        view.addSubview(collectionView)
        collectionView.addSubview(profileCoverView)
        collectionView.addSubview(profileHeaderView)
        expandedPhotoContainer.alpha = 0
        expandedPhotoContainer.clipsToBounds = true
        expandedAvatarView.isSquare = true
        expandedAvatarView.isUserInteractionEnabled = false
        expandedAvatarView.frame = expandedPhotoContainer.bounds
        expandedAvatarView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        expandedPhotoContainer.addSubview(expandedAvatarView)
        expandedVideoLayer.videoGravity = .resizeAspectFill
        expandedVideoLayer.isHidden = true
        expandedAvatarView.layer.addSublayer(expandedVideoLayer)
        expandedPhotoContainer.addGestureRecognizer(UITapGestureRecognizer(
            target: self,
            action: #selector(expandedAvatarTapped(_:)),
        ))
        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(expandedAvatarSwiped(_:)))
            swipe.direction = direction
            expandedPhotoContainer.addGestureRecognizer(swipe)
        }
        expandedPhotoIndicator.translatesAutoresizingMaskIntoConstraints = false
        expandedPhotoContainer.addSubview(expandedPhotoIndicator)
        NSLayoutConstraint.activate([
            expandedPhotoIndicatorTop,
            expandedPhotoIndicator.leadingAnchor.constraint(equalTo: expandedPhotoContainer.leadingAnchor, constant: 8),
            expandedPhotoIndicator.trailingAnchor.constraint(
                equalTo: expandedPhotoContainer.trailingAnchor,
                constant: -8,
            ),
            expandedPhotoIndicator.heightAnchor.constraint(equalToConstant: 2),
        ])
        expandedNameView.translatesAutoresizingMaskIntoConstraints = false
        expandedPhotoContainer.addSubview(expandedNameView)
        NSLayoutConstraint.activate([
            expandedNameView.leadingAnchor.constraint(equalTo: expandedPhotoContainer.leadingAnchor),
            expandedNameView.trailingAnchor.constraint(equalTo: expandedPhotoContainer.trailingAnchor),
            expandedNameView.bottomAnchor.constraint(equalTo: expandedPhotoContainer.bottomAnchor),
        ])
        collectionView.addSubview(expandedPhotoContainer)
        scrollingArea.translatesAutoresizingMaskIntoConstraints = false
        scrollingArea.scrollView = collectionView
        scrollingArea.currentDate = { [weak self] in self?.topMediaMonth() }
        scrollingArea.onOpenCalendar = { [weak self] in self?.openMediaCalendar() }
        scrollingArea.onBeginFastScrolling = { [weak self] in self?.showMediaCalendarTooltipIfNeeded() }
        // getSharedMediaScrollingTooltip: the tooltip until it has been shown once.
        let tooltipKey = "SharedMediaScrollingTooltipShown"
        if !UserDefaults.standard.bool(forKey: tooltipKey) {
            scrollingArea.tooltipText = L10n.telegram("SharedMedia.FastScrollTooltip")
            scrollingArea.onTooltipShown = { UserDefaults.standard.set(true, forKey: tooltipKey) }
        }
        view.addSubview(scrollingArea)
        profileCoverTopFill.translatesAutoresizingMaskIntoConstraints = false
        profileCoverTopFill.isUserInteractionEnabled = false
        profileCoverTopFill.isHidden = true
        view.insertSubview(profileCoverTopFill, belowSubview: collectionView)
        NSLayoutConstraint.activate([
            profileCoverTopFill.topAnchor.constraint(equalTo: view.topAnchor),
            profileCoverTopFill.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            profileCoverTopFill.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            profileCoverTopFill.bottomAnchor.constraint(equalTo: collectionView.topAnchor),
            collectionView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollingArea.topAnchor.constraint(equalTo: collectionView.topAnchor),
            scrollingArea.leadingAnchor.constraint(equalTo: collectionView.leadingAnchor),
            scrollingArea.trailingAnchor.constraint(equalTo: collectionView.trailingAnchor),
            scrollingArea.bottomAnchor.constraint(equalTo: collectionView.bottomAnchor),
        ])
    }

    private func updateProfileHeaderLayout() {
        // Between the side insets, as the sections under it keep to the safe area.
        let sideInsets = collectionView.safeAreaInsets
        let width = collectionView.bounds.width - sideInsets.left - sideInsets.right
        guard width > 0 else { return }
        let oldInset = collectionView.contentInset.top
        let distanceFromTop = collectionView.contentOffset.y + oldInset
        // The two-line title wraps within the header's 20 pt insets, less its icons.
        let titleIconsWidth = [titleStatusView, titleBadgeView]
            .filter { !$0.isHidden }
            .reduce(CGFloat(0)) { $0 + titleRow.spacing + $1.intrinsicContentSize.width }
        titleLabel.preferredMaxLayoutWidth = max(0, width - 40 - titleIconsWidth)
        let size = profileHeaderView.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel,
        )
        let headerHeight = ceil(size.height)
        guard headerHeight > 0 else { return }
        profileHeaderView.frame = CGRect(x: sideInsets.left, y: -headerHeight, width: width, height: headerHeight)
        // The expanded photo is square across the header's width, above it.
        let expandedSide = isAvatarExpanded ? width : 0
        // PeerInfoHeaderNode's expanded photo reaches the screen's top, under the bar: it grows up by the bar's height
        // and the list draws past its top edge while it is open.
        let barHeight = isAvatarExpanded ? collectionView.frame.minY : 0
        collectionView.clipsToBounds = !isAvatarExpanded
        expandedPhotoIndicatorTop.constant = barHeight + 8
        expandedPhotoContainer.frame = CGRect(
            x: sideInsets.left,
            y: -headerHeight - expandedSide - barHeight,
            width: width,
            height: width + barHeight,
        )
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        expandedVideoLayer.frame = CGRect(origin: .zero, size: expandedPhotoContainer.frame.size)
        CATransaction.commit()
        let height = headerHeight + expandedSide
        layoutProfileCover()
        #if DEBUG
            ProfileHeaderLayoutProbe.recordIfRequested(
                header: profileHeaderView, avatar: avatarView,
                title: titleRow,
                labels: [statusLabel, bioLabel, detailsLabel],
            )
        #endif
        guard abs(oldInset - height) > 0.5 else { return }
        let anchor = dataSource.map { source in
            PeerProfileViewport.capture(collectionView, messageID: { source.itemIdentifier(for: $0) })
        }
        collectionView.contentInset.top = height
        collectionView.verticalScrollIndicatorInsets.top = height
        collectionView.contentOffset.y = distanceFromTop - height
        if let anchor, anchor.messageID != nil {
            _ = anchor.restore(collectionView, indexPath: { dataSource.indexPath(for: $0) })
        }
    }

    private func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [weak self] _, environment in
            if self?.currentSharedTab == .savedChats {
                // The chat list's rows, which draw their own cards across the width.
                let size = NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1),
                    heightDimension: .absolute(ChatListCell.cardRowHeight),
                )
                let group = NSCollectionLayoutGroup.vertical(
                    layoutSize: size,
                    subitems: [NSCollectionLayoutItem(layoutSize: size)],
                )
                let section = NSCollectionLayoutSection(group: group)
                section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 20, trailing: 0)
                return section
            }
            if self?.currentSharedTab == .gifts {
                let section = Self.giftsSection(width: environment.container.effectiveContentSize.width)
                if self?.giftsPane?.showsCollectionTabs(canManage: self?.isMyProfile == true) == true {
                    section.boundarySupplementaryItems = [NSCollectionLayoutBoundarySupplementaryItem(
                        layoutSize: NSCollectionLayoutSize(
                            widthDimension: .fractionalWidth(1),
                            heightDimension: .absolute(StoryAlbumTabsView.height + 8),
                        ),
                        elementKind: UICollectionView.elementKindSectionHeader,
                        alignment: .top,
                    )]
                    // The tabs run the full width, as the albums' do; the tiles keep their 16 pt sides.
                    section.supplementaryContentInsetsReference = .none
                }
                return section
            }
            if self?.currentSharedTab.isStories == true {
                // PeerInfoStoryPaneNode: three tiles to a row, 0.81 as wide as they are tall, a point apart.
                let width = environment.container.effectiveContentSize.width
                let columns = telegramGridColumns(phoneColumns: 3, width: width)
                let side = floor((width - CGFloat(columns - 1)) / CGFloat(columns))
                let height = floor(side / ProfileStoryGridCell.aspectRatio)
                let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(
                    widthDimension: .absolute(side),
                    heightDimension: .absolute(height),
                ))
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: NSCollectionLayoutSize(
                        widthDimension: .fractionalWidth(1),
                        heightDimension: .absolute(height),
                    ),
                    repeatingSubitem: item,
                    count: columns,
                )
                group.interItemSpacing = .fixed(1)
                let section = NSCollectionLayoutSection(group: group)
                section.interGroupSpacing = 1
                section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 20, trailing: 0)
                if self?.showsAlbumTabs == true {
                    section.boundarySupplementaryItems = [NSCollectionLayoutBoundarySupplementaryItem(
                        layoutSize: NSCollectionLayoutSize(
                            widthDimension: .fractionalWidth(1),
                            heightDimension: .absolute(StoryAlbumTabsView.height),
                        ),
                        elementKind: UICollectionView.elementKindSectionHeader,
                        alignment: .top,
                    )]
                }
                return section
            }
            guard self?.currentSharedTab.isGrid == true else {
                let size = NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1),
                    heightDimension: .estimated(64),
                )
                let item = NSCollectionLayoutItem(layoutSize: size)
                let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [item])
                let section = NSCollectionLayoutSection(group: group)
                section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 20, trailing: 12)
                section.interGroupSpacing = 1
                return section
            }
            // SparseItemGrid: square tiles a point apart across the full width, the zoom level's count to a row.
            let width = environment.container.effectiveContentSize.width
            let columns = telegramGridColumns(
                phoneColumns: self?.currentSharedTab == .media ? self?.mediaColumns ?? 3 : 3,
                width: width,
            )
            let side = floor((width - CGFloat(columns - 1)) / CGFloat(columns))
            let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(
                widthDimension: .absolute(side),
                heightDimension: .absolute(side),
            ))
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1),
                    heightDimension: .absolute(side),
                ),
                repeatingSubitem: item,
                count: columns,
            )
            group.interItemSpacing = .fixed(1)
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = 1
            section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 20, trailing: 0)
            return section
        }
    }

    private func configureDataSource() {
        dataSource = UICollectionViewDiffableDataSource<Section, Int64>(
            collectionView: collectionView,
        ) { [weak self] collectionView, indexPath, id in
            guard let self else { return UICollectionViewCell() }
            if currentSharedTab == .savedChats {
                let cell = collectionView.dequeueReusableCell(
                    withReuseIdentifier: SavedChatRowCell.reuseIdentifier, for: indexPath,
                ) as? SavedChatRowCell
                if let chat = savedChatsPane?.chat(for: id) { cell?.configure(chat: chat, client: client) }
                return cell ?? UICollectionViewCell()
            }
            if currentSharedTab == .members {
                let cell = collectionView.dequeueReusableCell(
                    withReuseIdentifier: SharedMemberRowCell.reuseIdentifier, for: indexPath,
                ) as? SharedMemberRowCell
                if id == PeerProfileMembersPane.addMemberItem {
                    cell?.configureAddMember()
                } else if let row = membersPane?.row(for: id) {
                    cell?.configure(row: row, accountID: accountID, client: client)
                }
                return cell ?? UICollectionViewCell()
            }
            if currentSharedTab.isSimilar {
                guard let chat = similarByID[id],
                      let cell = collectionView.dequeueReusableCell(
                          withReuseIdentifier: SharedGroupRowCell.reuseIdentifier, for: indexPath,
                      ) as? SharedGroupRowCell
                else { return UICollectionViewCell() }
                cell.configure(chat: chat, subtitle: Self.similarSubtitle(chat), accountID: accountID, client: client)
                return cell
            }
            if currentSharedTab == .gifts {
                guard let gift = giftsPane?.gift(for: id),
                      let cell = collectionView.dequeueReusableCell(
                          withReuseIdentifier: ProfileGiftCell.reuseIdentifier, for: indexPath,
                      ) as? ProfileGiftCell
                else { return UICollectionViewCell() }
                cell.configure(gift: gift, client: client, isPinned: giftsPane?.isPinned(id))
                return cell
            }
            if currentSharedTab.isStories {
                guard let story = postsByID[id],
                      let cell = collectionView.dequeueReusableCell(
                          withReuseIdentifier: ProfileStoryGridCell.reuseIdentifier, for: indexPath,
                      ) as? ProfileStoryGridCell
                else { return UICollectionViewCell() }
                cell.configure(story: story, isPinned: pinnedPostIDs.contains(story.id), client: client)
                cell.setSelection(
                    isSelecting: selectedPostIDs != nil,
                    isSelected: selectedPostIDs?.contains(id) == true,
                )
                return cell
            }
            if currentSharedTab == .groupsInCommon {
                guard let chat = groupsByID[id],
                      let cell = collectionView.dequeueReusableCell(
                          withReuseIdentifier: SharedGroupRowCell.reuseIdentifier, for: indexPath,
                      ) as? SharedGroupRowCell
                else { return UICollectionViewCell() }
                cell.configure(chat: chat, subtitle: Self.groupSubtitle(chat), accountID: accountID, client: client)
                return cell
            }
            guard let message = messagesByID[id] else { return UICollectionViewCell() }
            guard sharedMessageRefresh?.allows(id) == true else {
                let state = sharedMessageRefresh?.state(for: id) ?? .loading
                if !currentSharedTab.isGrid {
                    let cell = collectionView.dequeueReusableCell(
                        withReuseIdentifier: SharedMediaRowCell.reuseIdentifier, for: indexPath,
                    ) as? SharedMediaRowCell
                    cell?.configurePending(state: state)
                    return cell ?? UICollectionViewCell()
                }
                let cell = collectionView.dequeueReusableCell(
                    withReuseIdentifier: SharedMediaPendingCell.reuseIdentifier, for: indexPath,
                ) as? SharedMediaPendingCell
                cell?.configure(state: state)
                return cell ?? UICollectionViewCell()
            }
            if currentSharedTab.isGrid {
                let cell = collectionView.dequeueReusableCell(
                    withReuseIdentifier: SharedMediaGridCell.reuseIdentifier,
                    for: indexPath,
                ) as? SharedMediaGridCell
                cell?.configure(
                    message: message,
                    context: mediaPlaybackContext,
                    permit: mediaRevealSession?.permit(for: message),
                )
                return cell ?? UICollectionViewCell()
            }
            if currentSharedTab == .audio || currentSharedTab == .voice,
               let cell = collectionView.dequeueReusableCell(
                   withReuseIdentifier: SharedAudioRowCell.reuseIdentifier,
                   for: indexPath,
               ) as? SharedAudioRowCell,
               cell.configure(message: message, isGlobalSearch: false, client: client, onNameResolved: { [weak self] in
                   self?.reconfigureSharedItem(id)
               })
            {
                cell.setDownloadProgress(sharedItemProgress[message.id])
                return cell
            }
            if currentSharedTab == .files, case .messageDocument = message.content,
               let cell = collectionView.dequeueReusableCell(
                   withReuseIdentifier: SharedFileRowCell.reuseIdentifier,
                   for: indexPath,
               ) as? SharedFileRowCell
            {
                cell.configure(message: message, isGlobalSearch: false, client: client)
                cell.setDownloadProgress(sharedItemProgress[message.id])
                return cell
            }
            if currentSharedTab == .links,
               let snippet = SharedLinkSnippet(message: message, includesDescription: true),
               let cell = collectionView.dequeueReusableCell(
                   withReuseIdentifier: SharedLinkRowCell.reuseIdentifier,
                   for: indexPath,
               ) as? SharedLinkRowCell
            {
                cell.configure(message: message, snippet: snippet, author: nil, client: client)
                return cell
            }
            let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: SharedMediaRowCell.reuseIdentifier,
                for: indexPath,
            ) as? SharedMediaRowCell
            cell?.configure(message: message)
            cell?.setDownloadProgress(sharedItemProgress[message.id])
            return cell ?? UICollectionViewCell()
        }
        dataSource.reorderingHandlers.canReorderItem = { [weak self] _ in
            self?.isReorderingPosts == true || self?.isReorderingGifts == true
        }
        dataSource.reorderingHandlers.didReorder = { [weak self] transaction in
            guard let self else { return }
            if isReorderingGifts {
                giftsPane?.setOrder(transaction.finalSnapshot.itemIdentifiers)
                giftOrderChanged = true
                return
            }
            posts = transaction.finalSnapshot.itemIdentifiers
            postOrderChanged = true
        }
        dataSource.supplementaryViewProvider = { [weak self] collectionView, kind, indexPath in
            let view = collectionView.dequeueReusableSupplementaryView(
                ofKind: kind, withReuseIdentifier: StoryAlbumTabsView.reuseIdentifier, for: indexPath,
            ) as? StoryAlbumTabsView
            if self?.currentSharedTab == .gifts {
                self?.configureGiftCollectionTabs(view)
            } else {
                self?.configureAlbumTabs(view)
            }
            return view
        }
    }

    private func openMediaGallery(selectedMessage: Message) {
        guard contextIsCurrent, presentedViewController == nil,
              sharedMessageRefresh?.allows(selectedMessage.id) == true,
              let mediaPlaybackContext, mediaPlaybackContext.isCurrent else { return }
        let messages = sortedSharedMessages.filter { message in
            guard sharedMessageRefresh?.allows(message.id) == true else { return false }
            return switch message.content {
            case .messagePhoto,
                 .messageVideo:
                true
            default:
                false
            }
        }
        guard messages.contains(where: { $0.id == selectedMessage.id }) else { return }
        let transitionSource = mediaTransitionTarget(for: selectedMessage.id)
        let gallery = MediaGalleryViewController(
            messages: messages,
            selection: selectedMessage.id,
            totalMessageCount: sharedTotalMessageCount,
            tdlib: .shared,
            actionClient: client,
            sourceLocation: ChatLocation(
                accountID: accountID,
                chatID: customChat.id,
                clientID: client.id,
                topic: topic,
            ),
            playbackContext: mediaPlaybackContext,
            mediaRevealSession: mediaRevealSession,
            transitionSource: transitionSource,
            transitionSourceProvider: { [weak self] messageID in
                self?.mediaTransitionTarget(for: messageID)
            },
        )
        let originatingTab = currentSharedTab
        gallery.paginationIsCurrent = { [weak self] in
            guard let self else { return false }
            return contextIsCurrent && currentSharedTab == originatingTab
        }
        gallery.onRequestMoreMessages = { [weak self] in
            guard let self, contextIsCurrent, currentSharedTab == originatingTab else { return }
            loadMore()
        }
        gallery.contextIsCurrent = { [weak self] in
            // A same-account client renewal keeps the route: the gallery reloads its items through the renewed
            // client, and this profile is replaced once the gallery closes.
            guard let self else { return false }
            return TDLib.shared.activeAccountID == accountID && !clientOwnerRetired && !restorationIdentity.revoked
        }
        gallery.onPrepareOpenMessageID = onPrepareGalleryReturn
        gallery.openInChatTransitionSourceProvider = galleryReturnTarget
        gallery.onOpenMessageTransitionCompleted = onGalleryReturnCompleted
        gallery.onGalleryRestored = { [weak self] restoredGallery in
            guard let self, contextIsCurrent, currentSharedTab == originatingTab else { return }
            activeMediaGallery = restoredGallery
            let messages = sortedSharedMessages
            restoredGallery.updateMessages(
                messages,
                pendingRevisionIDs: Set(messages.lazy
                    .filter { self.sharedMessageRefresh?.allows($0.id) != true }
                    .map(\.id)),
            )
            restoredGallery.updateTotalMessageCount(sharedTotalMessageCount)
        }
        gallery.onSelectedMessageChanged = { [weak self] messageID in
            // Telegram scrolls the pane to the gallery's item, so closing flies back into a visible cell.
            guard let self, isViewLoaded, currentSharedTab == originatingTab,
                  let path = dataSource.indexPath(for: messageID),
                  let frame = collectionView.layoutAttributesForItem(at: path)?.frame else { return }
            let visible = collectionView.bounds.inset(by: collectionView.adjustedContentInset)
            guard !visible.contains(frame) else { return }
            collectionView.scrollToItem(at: path, at: .centeredVertically, animated: false)
        }
        gallery.onDismissed = { [weak self, weak gallery] in
            guard let self, let gallery, activeMediaGallery === gallery else { return }
            activeMediaGallery = nil
            // A client renewed while the gallery covered this profile replaces the profile now, without waiting
            // for the next scroll.
            DispatchQueue.main.async { [weak self] in
                guard let self, !contextIsCurrent else { return }
                handleAccountChange()
            }
        }
        activeMediaGallery = gallery
        (navigationController ?? self).present(gallery, animated: true)
    }

    private func mediaTransitionTarget(for messageID: Int64) -> MediaGalleryTransitionTarget? {
        guard contextIsCurrent, sharedMessageRefresh?.allows(messageID) == true, let message = messagesByID[messageID],
              let indexPath = dataSource.indexPath(for: messageID),
              let cell = collectionView.cellForItem(at: indexPath) as? SharedMediaGridCell
        else { return nil }
        cell.refreshRevealState()
        return cell.transitionTarget(for: messageID) { [weak self, weak cell] in
            guard let self, let cell, contextIsCurrent, sharedMessageRefresh?.allows(messageID) == true,
                  let currentIndexPath = dataSource.indexPath(for: messageID),
                  let current = messagesByID[messageID],
                  MediaRevealSession.Key(message: current) == MediaRevealSession.Key(message: message)
            else { return false }
            return collectionView.cellForItem(at: currentIndexPath) === cell
        }
    }

    /// Source lifetime is independent of view lifetime: a Profile underneath
    /// Members may remain unloaded across more than one replacement epoch.
    private func observeClientOwnership() {
        TDLib.shared
            .activeClientChanges
            .sink { [weak self] source in
                self?.handleClientSource(source, actorID: TDLib.shared.activeAccount?.userID)
            }
            .store(in: &cancellables)
        TDLib.shared
            .readyClientChanges
            .sink { [weak self] source in
                self?.handleClientReadiness(source)
            }
            .store(in: &cancellables)
        nc.publisher(&cancellables, for: .telegramAccountsChanged) { [weak self] _ in
            self?.restorationIdentity.observe(
                source: TDLib.shared.activeUpdateSource,
                actorID: TDLib.shared.activeAccount?.userID,
            )
            self?.handleAccountChange()
        }
    }

    private func handleClientSource(_ source: TdUpdateSource, actorID: Int64?) {
        restorationIdentity.observe(source: source, actorID: actorID)
        if preparedMetadata?.0 != source { preparedMetadata = nil }
        metadataPreparation.cancel()
        handleAccountChange()
    }

    private func handleClientReadiness(_ source: TdUpdateSource?) {
        restorationIdentity.readySource = source
        if source == nil { metadataPreparation.cancel() }
        if isViewLoaded {
            if source == restorationIdentity.origin {
                if sharedMessageRefresh == nil { configureSharedMessageRefresh() }
                // The pane counts and the Groups pane read once this client is ready.
                if !sharedTabCountsLoaded, sharedTabCountTask == nil { loadSharedTabAvailability() }
                resumeSharedHistoryIfNeeded()
            } else {
                sharedMessageRefresh?.stop()
                sharedMessageRefresh = nil
                historyTask?.cancel()
                historyTask = nil
                sharedTabCountTask?.cancel()
                sharedTabCountTask = nil
                groupsInCommonGeneration &+= 1
                groupsInCommonTask?.cancel()
                groupsInCommonTask = nil
                similarGeneration &+= 1
                similarTask?.cancel()
                similarTask = nil
                membersPane?.suspend()
                savedChatsPane?.suspend()
                if source.map({ $0.accountID != accountID }) ?? false || !keepsGalleryThroughClientRenewal {
                    revokeSharedMessages(Set(messagesByID.keys), closesGallery: true)
                }
            }
        }
        retryClientRestoration()
    }

    private func observeAccount() {
        nc.publisher(&cancellables, for: .updateChatTitle) { [weak self] update in
            self?.handleChatTitleUpdate(update)
        }
        nc.publisher(&cancellables, for: .updateChatAccentColors) { [weak self] update in
            guard let self, contextIsCurrent, update.chatId == customChat.id else { return }
            profileAccentColorID = update.profileAccentColorId
            applyProfileColor()
            updateProfileHeaderLayout()
        }
        nc.publisher(&cancellables, for: .updateChatPhoto) { [weak self] update in
            self?.handleChatPhotoUpdate(update)
        }
        nc.publisher(&cancellables, for: .updateUserStatus) { [weak self] update in
            self?.handleUserStatusUpdate(update)
        }
        nc.publisher(&cancellables, for: .updateUser) { [weak self] update in
            self?.handleUserUpdate(update)
        }
        nc.scopedPublisher(&cancellables, for: .updateChatPermissions) { [weak self] event in
            guard let self, contextIsCurrent,
                  infoPermission.updatePermissions(event.value, source: event.source)
            else { return }
            scheduleMetadataRender()
        }
        nc.scopedPublisher(&cancellables, for: .updateBasicGroup) { [weak self] event in
            self?.handleBasicGroupUpdate(event.value, source: event.source)
        }
        nc.scopedPublisher(&cancellables, for: .updateSupergroup) { [weak self] event in
            self?.handleSupergroupUpdate(event.value, source: event.source)
        }
        nc.publisher(&cancellables, for: .updateUserFullInfo) { [weak self] update in
            self?.handleUserFullInfoUpdate(update)
        }
        nc.publisher(&cancellables, for: .updateBasicGroupFullInfo) { [weak self] update in
            self?.handleBasicGroupFullInfoUpdate(update)
        }
        onlineMemberCount = TelegramChatListStore.shared.onlineMemberCount(chatID: customChat.id, clientID: client.id)
        TelegramChatListStore.shared
            .onlineMemberCountChanges
            .filter { [chatID = customChat.id] in $0 == chatID }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] chatID in
                guard let self, contextIsCurrent else { return }
                onlineMemberCount = TelegramChatListStore.shared.onlineMemberCount(chatID: chatID, clientID: client.id)
                scheduleMetadataRender()
            }
            .store(in: &cancellables)
        nc.publisher(&cancellables, for: .updateSupergroupFullInfo) { [weak self] update in
            self?.handleSupergroupFullInfoUpdate(update)
        }
        nc.scopedPublisher(&cancellables, for: .updateMessageContent) { [weak self] event in
            self?.sharedMessageRefresh?.invalidate(
                id: event.value.messageId,
                chatID: event.value.chatId,
                source: event.source,
            )
        }
        nc.scopedPublisher(&cancellables, for: .updateMessageEdited) { [weak self] event in
            self?.sharedMessageRefresh?.invalidate(
                id: event.value.messageId,
                chatID: event.value.chatId,
                source: event.source,
            )
        }
        nc.scopedPublisher(&cancellables, for: .updateDeleteMessages) { [weak self] event in
            self?.sharedMessageRefresh?.delete(event.value, source: event.source)
        }
        nc.scopedPublisher(&cancellables, for: .updateNewMessage) { [weak self] event in
            self?.receiveNewSharedMessage(event.value.message, source: event.source)
        }
        nc.scopedPublisher(&cancellables, for: .updateMessageSendSucceeded) { [weak self] event in
            self?.receiveNewSharedMessage(event.value.message, source: event.source)
        }
    }

    private func receiveNewSharedMessage(_ message: Message, source: TdUpdateSource) {
        guard contextIsCurrent, message.chatId == customChat.id, messagesByID[message.id] == nil,
              let sharedMessageRefresh else { return }
        sharedMessageRefresh.receiveNew(message, source: source)
        if messagesByID[message.id] != nil, let total = sharedTotalMessageCount {
            sharedTotalMessageCount = total + 1
        }
    }

    private func handleAccountChange() {
        guard !contextIsCurrent, !editorRetention.shouldRetain(
            parent: self, accountID: accountID, currentAccountID: TDLib.shared.activeAccountID,
        ) else { return }
        if !restorationIdentity.revoked, membersChild?.retainsMemberTag(
            parent: self, accountID: accountID, actorID: accountUserID, chatID: customChat.id,
        ) == true { return }
        if canWaitForClientRestoration {
            // The replacement usually lands within a frame; the prompt marks only a restoration that takes longer.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, !clientOwnerRetired, !contextIsCurrent, canWaitForClientRestoration else { return }
                navigationItem.prompt = L10n.betterTG("Session.Reconnecting")
            }
            retryClientRestoration()
            return
        }
        if keepsGalleryThroughClientRenewal { return }
        let leaveProfile: () -> Void = { [weak self] in
            guard let self,
                  let navigationController,
                  let profileIndex = navigationController.viewControllers.firstIndex(where: { $0 === self }),
                  profileIndex > 0
            else { return }
            navigationController.setViewControllers(
                Array(navigationController.viewControllers.prefix(upTo: profileIndex)),
                animated: false,
            )
        }
        if let activeMediaGallery {
            activeMediaGallery.invalidateForContextChange(completion: leaveProfile)
            return
        }
        if presentedViewController != nil {
            dismiss(animated: false, completion: leaveProfile)
        } else {
            leaveProfile()
        }
    }

    private func handleChatTitleUpdate(_ update: UpdateChatTitle) {
        guard contextIsCurrent, update.chatId == customChat.id else { return }
        currentChatTitle = update.title
        scheduleMetadataRender()
        refreshChatMetadata()
    }

    private func handleChatPhotoUpdate(_ update: UpdateChatPhoto) {
        guard contextIsCurrent, update.chatId == customChat.id else { return }
        currentChatPhotoInfo = update.photo
        currentProfilePhoto = nil
        hasHydratedFullInfo = false
        resetAvatarGalleryForMetadataChange()
        scheduleMetadataRender()
        refreshChatMetadata()
        loadProfileInfo()
    }

    private func handleUserStatusUpdate(_ update: UpdateUserStatus) {
        // A bot's status is its users, not a presence.
        guard contextIsCurrent, update.userId == customChat.user?.id, customChat.bot == nil,
              !isMyProfile else { return }
        currentStatusText = isSelfProfile ? "" : Self.statusText(for: update.status)
        currentStatusIsOnline = !isSelfProfile && Self.isOnline(update.status)
        scheduleMetadataRender()
    }

    private func handleUserUpdate(_ update: UpdateUser) {
        guard contextIsCurrent, update.user.id == customChat.user?.id else { return }
        metadataGeneration &+= 1
        chatMetadataTask?.cancel()
        chatMetadataTask = nil
        customChat.updatePrivateUser(update.user)
        if currentUserProfilePhoto?.id != update.user.profilePhoto?.id {
            currentUserProfilePhoto = update.user.profilePhoto
            resetAvatarGalleryForMetadataChange()
        } else {
            currentUserProfilePhoto = update.user.profilePhoto
        }
        let name = [update.user.firstName, update.user.lastName].filter { !$0.isEmpty }.joined(separator: " ")
        if !name.isEmpty, !isSavedMessagesProfile {
            currentChatTitle = name
        }
        if !isMyProfile {
            currentStatusText = isSelfProfile ? "" : Self.statusText(for: customChat)
            currentStatusIsOnline = !isSelfProfile && customChat.bot == nil && Self.isOnline(update.user.status)
        }
        currentDetailTexts = update.user.usernames?.activeUsernames.map { "@\($0)" } ?? []
        if !update.user.phoneNumber.isEmpty {
            currentDetailTexts.append("+\(update.user.phoneNumber)")
        }
        scheduleMetadataRender()
        loadProfileInfo()
    }

    private func handleBasicGroupUpdate(_ update: UpdateBasicGroup, source: TdUpdateSource) {
        guard contextIsCurrent, update.basicGroup.id == customChat.group?.id,
              infoPermission.updateStatus(
                  update.basicGroup.status,
                  chatType: .chatTypeBasicGroup(.init(basicGroupId: update.basicGroup.id)), source: source,
              )
        else { return }
        customChat.type = .group(update.basicGroup)
        currentStatusText = Self.memberCountText(update.basicGroup.memberCount, isChannel: false)
        scheduleMetadataRender()
    }

    private func handleSupergroupUpdate(_ update: UpdateSupergroup, source: TdUpdateSource) {
        guard contextIsCurrent, update.supergroup.id == customChat.supergroup?.id,
              infoPermission.updateStatus(
                  update.supergroup.status,
                  chatType: .chatTypeSupergroup(.init(
                      supergroupId: update.supergroup.id,
                      isChannel: update.supergroup.isChannel,
                  )), source: source,
              )
        else { return }
        customChat.type = .supergroup(update.supergroup)
        currentStatusText =
            if update.supergroup.memberCount > 0 {
                Self.memberCountText(update.supergroup.memberCount, isChannel: update.supergroup.isChannel)
            } else {
                Self.kindText(isChannel: update.supergroup.isChannel, isForum: update.supergroup.isForum)
            }
        currentDetailTexts = update.supergroup.usernames?.activeUsernames.map { "@\($0)" } ?? []
        scheduleMetadataRender()
    }

    private func handleUserFullInfoUpdate(_ update: UpdateUserFullInfo) {
        guard contextIsCurrent,
              update.userId == customChat.user?.id,
              let user = customChat.user
        else { return }
        fullInfoGeneration &+= 1
        infoTask?.cancel()
        infoTask = nil
        applyUserFullInfo(update.userFullInfo, user: user)
    }

    private func handleBasicGroupFullInfoUpdate(_ update: UpdateBasicGroupFullInfo) {
        guard contextIsCurrent,
              update.basicGroupId == customChat.group?.id
        else { return }
        fullInfoGeneration &+= 1
        infoTask?.cancel()
        infoTask = nil
        currentBasicGroupMembers = update.basicGroupFullInfo.members
        membersInfoLoaded = true
        updateSharedTabAvailability()
        applyFullInfo(
            bio: update.basicGroupFullInfo.description,
            details: [],
            status: nil,
            photo: update.basicGroupFullInfo.photo,
        )
    }

    private func handleSupergroupFullInfoUpdate(_ update: UpdateSupergroupFullInfo) {
        guard contextIsCurrent,
              let group = customChat.supergroup,
              update.supergroupId == group.id
        else { return }
        fullInfoGeneration &+= 1
        infoTask?.cancel()
        infoTask = nil
        if update.supergroupFullInfo.communityId != communityID { loadCommunity() }
        currentSupergroupCanGetMembers = update.supergroupFullInfo.canGetMembers
        currentCanGetStatistics = update.supergroupFullInfo.canGetStatistics
        currentSupergroupMemberCount = update.supergroupFullInfo.memberCount
        membersInfoLoaded = true
        applyGiftCount(update.supergroupFullInfo.giftCount)
        updateSharedTabAvailability()
        applyFullInfo(
            bio: update.supergroupFullInfo.description,
            details: group.usernames?.activeUsernames.map { "@\($0)" } ?? [],
            status: update.supergroupFullInfo.memberCount > 0
                ? Self.memberCountText(update.supergroupFullInfo.memberCount, isChannel: group.isChannel)
                : nil,
            photo: update.supergroupFullInfo.photo,
        )
    }

    private func refreshInfoPermission() {
        guard contextIsCurrent, let accountUserID else { return }
        switch infoPermission.chatType {
        case .chatTypeBasicGroup,
             .chatTypeSupergroup: break
        case .chatTypePrivate,
             .chatTypeSecret: return
        }
        let authorization = PeerProfileInfoEditAuthorization.live(
            accountID: accountID, actorUserID: accountUserID, chatID: customChat.id, client: client,
        )
        let revision = infoPermission.revision
        permissionTask?.cancel()
        permissionTask = Task { [weak self] in
            guard let self else { return }
            do {
                let snapshot = try await authorization.loadSnapshot()
                guard !Task.isCancelled, contextIsCurrent else { return }
                infoPermission.refresh(
                    chatID: snapshot.chatID, chatType: snapshot.chatType, permissions: snapshot.permissions,
                    status: snapshot.status, ifRevision: revision,
                )
                permissionTask = nil
                scheduleMetadataRender()
            } catch {
                guard !Task.isCancelled, contextIsCurrent else { return }
                permissionTask = nil
            }
        }
    }

    private func refreshChatMetadata() {
        metadataGeneration &+= 1
        let generation = metadataGeneration
        chatMetadataTask?.cancel()
        chatMetadataTask = Task { [weak self] in
            guard let self else { return }
            let chat = try? await client.getChat(chatId: customChat.id)
            guard !Task.isCancelled,
                  contextIsCurrent,
                  metadataGeneration == generation,
                  let chat
            else { return }
            customChat.chat = chat
            if !isMyProfile {
                currentChatTitle = isSelfProfile ? L10n.telegram("Conversation.SavedMessages") : chat.title
            }
            if currentChatPhotoInfo != chat.photo {
                currentProfilePhoto = nil
                hasHydratedFullInfo = false
                resetAvatarGalleryForMetadataChange()
            }
            currentChatPhotoInfo = chat.photo
            chatMetadataTask = nil
            scheduleMetadataRender()
        }
    }

    private func applyUserFullInfo(_ info: UserFullInfo, user: User) {
        var details = user.usernames?.activeUsernames.map { "@\($0)" } ?? []
        if !user.phoneNumber.isEmpty {
            details.append("+\(user.phoneNumber)")
        }
        let signature = UserPhotoRoleSignature(
            mainID: info.photo?.id,
            personalID: isSelfProfile ? nil : info.personalPhoto?.id,
            publicID: info.publicPhoto?.id,
        )
        let selectedPhoto = isSelfProfile
            ? info.photo
            : (info.personalPhoto ?? info.photo ?? info.publicPhoto)
        let photoIDWillChange = hasHydratedFullInfo && currentProfilePhoto?.id != selectedPhoto?.id
        let roleSignatureChanged = currentUserPhotoRoleSignature != signature
        currentUserPhotoRoleSignature = signature
        applyFullInfo(
            bio: info.bio?.text ?? info.botInfo?.description ?? info.botInfo?.shortDescription,
            details: details,
            status: nil,
            photo: selectedPhoto,
        )
        applyGiftCount(info.giftCount)
        applyProfileMusic(info.firstProfileAudio)
        loadPersonalChannel(info.personalChatId)
        applyUnofficialWarning(info.usesUnofficialApp)
        applyInfoRows(info)
        if !isSelfProfile, groupsInCommonCount != info.groupInCommonCount {
            groupsInCommonCount = info.groupInCommonCount
            updateSharedTabAvailability()
        }
        if roleSignatureChanged, !photoIDWillChange, activeAvatarGallery != nil {
            resetAvatarGalleryForMetadataChange()
        }
    }

    /// peerInfoProfileMusic: the strip under the buttons shows the user's first profile track.
    private func applyProfileMusic(_ audio: Audio?) {
        if let audio { musicStripView.configure(audio) }
        guard musicStripView.isHidden != (audio == nil) else { return }
        musicStripView.isHidden = audio == nil
        (musicStripView.superview as? UIStackView)?.setCustomSpacing(audio == nil ? 20 : 4, after: actionStack)
    }

    /// displaySavedMusic: the playlist opens at the playing track of this profile's music, or plays the profile's
    /// first track from the top and opens at it.
    @objc private func musicStripPressed() {
        guard let user = customChat.user, !isOpeningMusic else { return }
        let owner = ProfileMusicPlaylist.Owner(accountID: accountID, userID: user.id)
        if let item = Media.shared.nowPlaying, item.isProfileAudio, item.accountID == accountID,
           item.chatID == user.id
        {
            MusicPlayerViewController.presentProfileMusic(from: self, item: item)
            return
        }
        isOpeningMusic = true
        let client = client
        let fallback = lastUserFullInfo?.firstProfileAudio
        Task { [weak self] in
            let playlist = ProfileMusicPlaylist.shared
            await playlist.reload(owner, client: client)
            guard let self else { return }
            isOpeningMusic = false
            let first = playlist.owner == owner ? playlist.audios.first : nil
            guard let audio = first ?? fallback else { return }
            VoicePlaylistContinuation.shared.playProfileAudio(audio, owner: owner, client: client)
            MusicPlayerViewController.presentProfileMusic(
                from: self,
                item: ProfileMusicPlaylist.item(audio, owner: owner),
            )
        }
    }

    /// PeerInfoProfileItems' peerInfo rows the header doesn't show: the date of birth with the age ("birthday today" on
    /// the day), the account's notes on the person, "only visible to you", and a business's hours and address.
    private func applyInfoRows(_ info: UserFullInfo) {
        lastUserFullInfo = info
        var rows = [ProfileInfoCardView.Row]()
        if let birthdate = info.birthdate {
            infoBirthdate = birthdate
            rows.append(.value(
                label: L10n.telegram(birthdate.isToday ? "UserInfo.BirthdayToday" : "UserInfo.Birthday"),
                text: birthdate.compactText,
                tapOpensMenu: isMyProfile,
            ))
        }
        if let note = info.note?.text.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            rows.append(.value(
                label: L10n.telegram("PeerInfo.Notes"), rightLabel: L10n.telegram("PeerInfo.NotesInfo"), text: note,
            ))
        }
        if let hours = info.businessInfo?.openingHours, !hours.openingHours.isEmpty {
            let ranges = { (hours: TDNativeBusinessOpeningHours?) in
                (hours?.openingHours ?? []).map { $0.startMinute..<$0.endMinute }
            }
            let local = info.businessInfo?.localOpeningHours
            rows.append(.hours(.init(
                timeZoneID: hours.timeZoneId,
                intervals: ranges(hours),
                localIntervals: local == nil ? ranges(hours) : ranges(local),
            )))
        }
        businessLocation = info.businessInfo?.location
        #if DEBUG
            // `-ui-probe-business-info`: My Profile shows a New York business, weekdays 9 to 18 and Saturday to 2 at
            // night, at Times Square.
            if isSelfProfile, ProcessInfo.processInfo.arguments.contains("-ui-probe-business-info") {
                let day = 24 * 60
                let hours = (0..<5)
                    .map { $0 * day + 9 * 60..<$0 * day + 18 * 60 } + [5 * day + 10 * 60..<6 * day + 2 * 60]
                let offset = ((Foundation.TimeZone.current.secondsFromGMT()
                        - (Foundation.TimeZone(identifier: "America/New_York")?.secondsFromGMT() ?? 0)) / 60)
                rows.append(.hours(.init(
                    timeZoneID: "America/New_York", intervals: hours,
                    localIntervals: hours.map { $0.lowerBound + offset..<$0.upperBound + offset },
                )))
                businessLocation = TDNativeBusinessLocation(
                    location: TDNativeLocation(latitude: 40.758, longitude: -73.9855, horizontalAccuracy: 0),
                    address: "Times Square, New York",
                )
            }
        #endif
        if let location = businessLocation, !location.address.isEmpty {
            rows.append(.address(
                label: L10n.telegram("PeerInfo.Location.Label"), text: location.address,
                opens: location.location != nil,
            ))
        }
        // PeerInfoProfileItems' Add to Contacts: a person, not a bot, who isn't a contact yet; never the account
        // itself, here or as Saved Messages.
        if !isSelfProfile, !addedToContacts, let user = customChat.user, !user.isContact,
           case .userTypeRegular = user.type
        {
            rows.append(.action(id: "addContact", title: L10n.telegram("PeerInfo.AddToContacts")))
        }
        // Unblock for one who is blocked; Block User for a person who isn't a contact or Telegram's support.
        if !isSelfProfile, let user = customChat.user {
            let isBlocked = blockedOverride ?? (info.blockList != nil)
            let isBot =
                if case .userTypeBot = user.type {
                    true
                } else {
                    false
                }
            if isBlocked {
                rows.append(.action(
                    id: "unblock", title: L10n.telegram(isBot ? "Bot.Unblock" : "Conversation.Unblock"),
                ))
            } else if !user.isContact, !addedToContacts, !user.isSupport, case .userTypeRegular = user.type {
                rows.append(.action(
                    id: "block", title: L10n.telegram("Conversation.BlockUser"), isDestructive: true,
                ))
            }
        }
        // A bot someone else owns gets Report; one that works with groups Add to Group or Channel, with its note.
        var footer: String?
        if let bot = customChat.bot {
            if !bot.canBeEdited {
                rows.append(.action(id: "reportBot", title: L10n.telegram("ReportPeer.Report")))
            }
            if bot.canJoinGroups, info.botVerification == nil {
                rows.append(.action(id: "addBotToChat", title: L10n.telegram("Bot.AddToChat")))
                footer = L10n.telegram("Bot.AddToChatInfo")
            }
        }
        infoFooterLabel.text = footer
        infoFooterLabel.isHidden = footer == nil
        #if DEBUG
            // `-ui-probe-topic-link`: My Profile shows a private topic's share link and its note.
            if isSelfProfile, ProcessInfo.processInfo.arguments.contains("-ui-probe-topic-link") {
                rows.append(.link(label: L10n.telegram("Channel.LinkItem"), text: "https://t.me/c/1234567890/42"))
                footer = L10n.telegram("PeerInfo.PrivateShareLinkInfo")
                infoFooterLabel.text = footer
                infoFooterLabel.isHidden = false
            }
        #endif
        // PeerInfoProfileItems' Encryption Key in a secret chat whose key is set.
        if let keyHash = secretKeyHash {
            rows.append(.disclosure(
                title: L10n.telegram("Profile.EncryptionKey"),
                image: SecretChatKeyViewController.keyImage(keyHash, side: 24),
            ))
        } else {
            loadSecretKeyIfNeeded()
        }
        guard rows != infoCardView.rows else { return }
        infoCardView.configure(rows: rows)
        view.setNeedsLayout()
    }

    /// PeerInfoProfileItems' personal channel: the user's channel (getChat, its subscribers from getSupergroup) under
    /// the
    /// buttons; nothing while the user has none.
    private func loadPersonalChannel(_ chatID: Int64) {
        guard chatID != personalChannelID else { return }
        personalChannelID = chatID
        personalChannelTask?.cancel()
        guard chatID != 0 else {
            personalChannelView.isHidden = true
            return
        }
        let client = client
        let accountID = accountID
        personalChannelTask = Task { [weak self] in
            guard let chat = try? await client.getChat(chatId: chatID) else { return }
            var subscribers = 0
            if case .chatTypeSupergroup(let type) = chat.type,
               let supergroup = try? await client.getSupergroup(supergroupId: type.supergroupId)
            {
                subscribers = supergroup.memberCount
            }
            guard let self, !Task.isCancelled, personalChannelID == chatID else { return }
            personalChannelView.configure(chat: chat, subscribers: subscribers, client: client, accountID: accountID)
            personalChannelView.isHidden = false
            view.setNeedsLayout()
        }
    }

    /// openBirthdayContextMenu, openNoteContextMenu, openWorkingHoursContextMenu and openBusinessLocationContextMenu:
    /// Edit on My Profile's birthday and on a contact's notes, Open for a place on the map, and Copy with its toast.
    /// The business's own Edit and Remove belong to Telegram Business, which BetterTG leaves out.
    private func openInfoRowMenu(_ row: ProfileInfoCardView.Row, from sourceView: UIView) {
        guard contextIsCurrent, presentedViewController == nil else { return }
        var actions = [TelegramContextMenuAction]()
        let copy = { [weak self] (text: String, title: String, toast: String) in
            TelegramContextMenuAction(title: L10n.telegram(title), image: UIImage(systemName: "doc.on.doc")) {
                UIPasteboard.general.string = text
                self?.showInfoToast(L10n.telegram(toast))
            }
        }
        switch row {
        case .value(_, let rightLabel, let text, _):
            if rightLabel != nil {
                if customChat.user?.isContact == true {
                    actions.append(TelegramContextMenuAction(
                        title: L10n.telegram("PeerInfo.NoteActionEdit"), image: UIImage(systemName: "pencil"),
                    ) { [weak self] in self?.editPressed() })
                }
                actions.append(copy(text, "PeerInfo.NoteActionCopy", "PeerInfo.ToastNoteCopied"))
            } else if let birthdate = infoBirthdate {
                if isMyProfile {
                    actions.append(TelegramContextMenuAction(
                        title: L10n.telegram("MyProfile.BirthdayActionEdit"), image: UIImage(systemName: "pencil"),
                    ) { [weak self] in
                        let profile = EditProfileViewController()
                        profile.opening = .birthday
                        self?.navigationController?.pushViewController(profile, animated: true)
                    })
                }
                actions.append(copy(
                    birthdate.compactText(showsAge: false), "MyProfile.BirthdayActionCopy",
                    "MyProfile.ToastBirthdayCopied",
                ))
            }
        case .action,
             .disclosure:
            break
        case .link(_, let link):
            actions.append(TelegramContextMenuAction(
                title: L10n.telegram("Conversation.ContextMenuCopyLink"), image: UIImage(systemName: "doc.on.doc"),
            ) { [weak self] in
                UIPasteboard.general.string = link
                self?.showInfoToast(L10n.telegram("Conversation.LinkCopied"))
            })
            actions.append(TelegramContextMenuAction(
                title: L10n.telegram("Conversation.ContextMenuShare"),
                image: UIImage(systemName: "square.and.arrow.up"),
            ) { [weak self] in
                guard let self, let url = URL(string: link) else { return }
                let share = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                share.popoverPresentationController?.sourceView = sourceView
                present(share, animated: true)
            })
        case .hours(let hours):
            actions.append(copy(
                BusinessHoursRowView.copyText(hours),
                "MyProfile.HoursActionCopy",
                "MyProfile.ToastHoursCopied",
            ))
        case .address(_, let text, let opens):
            if opens {
                actions.append(TelegramContextMenuAction(
                    title: L10n.telegram("MyProfile.LocationActionOpen"),
                    image: UIImage(systemName: "mappin.and.ellipse"),
                ) { [weak self] in self?.openBusinessLocation() })
            }
            actions.append(copy(text, "MyProfile.LocationActionCopy", "MyProfile.ToastLocationCopied"))
        }
        guard !actions.isEmpty else { return }
        presentTelegramContextMenu(sourceView: sourceView, actions: actions, presentationStyle: .menuOnly)
    }

    /// PeerInfoProfileItems' share link in a forum topic's profile (getForumTopicLink), with "This link will work only
    /// for group members." under a private one.
    private func loadTopicLink() {
        guard case .messageTopicForum(let forum) = topic, topicLinkTask == nil else { return }
        let client = client
        let chatID = customChat.id
        topicLinkTask = Task { [weak self] in
            guard let link = try? await client.send(TDNativeRequests.getForumTopicLink(
                chatId: chatID, forumTopicId: forum.forumTopicId,
            )), let self, contextIsCurrent else { return }
            infoCardView.configure(rows: [.link(label: L10n.telegram("Channel.LinkItem"), text: link.link)])
            infoFooterLabel.text = link.isPublic ? nil : L10n.telegram("PeerInfo.PrivateShareLinkInfo")
            infoFooterLabel.isHidden = link.isPublic
            view.setNeedsLayout()
        }
    }

    /// PeerInfoProfileItems' unofficial client warning (`unofficialSecurityRisk`): "… uses an unofficial Telegram
    /// client – messages to this user may be less secure."
    private func applyUnofficialWarning(_ usesUnofficialApp: Bool) {
        var shows = usesUnofficialApp && !isMyProfile
        #if DEBUG
            // `-ui-probe-unofficial-app`: My Profile reads as an unofficial client's user.
            if isSelfProfile, ProcessInfo.processInfo.arguments.contains("-ui-probe-unofficial-app") { shows = true }
        #endif
        guard shows != !unofficialWarningView.isHidden else { return }
        let user = customChat.user
        let name = user.map { $0.firstName.isEmpty ? $0.lastName : $0.firstName } ?? profileTitle()
        unofficialWarningView.text = L10n.telegram("PeerInfo.UnofficialSecurityRisk", name)
        unofficialWarningView.isHidden = !shows
        view.setNeedsLayout()
    }

    /// getSecretChat's keyHash once the secret chat is ready; the rows follow.
    private func loadSecretKeyIfNeeded() {
        guard secretKeyTask == nil else { return }
        #if DEBUG
            // `-ui-probe-secret-key`: My Profile shows a made-up key.
            if isSelfProfile, ProcessInfo.processInfo.arguments.contains("-ui-probe-secret-key") {
                secretKeyTask = Task {}
                secretKeyHash = Data((0..<36).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) })
                DispatchQueue.main.async { [weak self] in
                    guard let self, let info = lastUserFullInfo else { return }
                    applyInfoRows(info)
                }
                return
            }
        #endif
        guard case .chatTypeSecret(let secret) = customChat.chat.type else { return }
        let client = client
        secretKeyTask = Task { [weak self] in
            guard let chat = try? await client.getSecretChat(secretChatId: secret.secretChatId),
                  case .secretChatStateReady = chat.state, !chat.keyHash.isEmpty,
                  let self, contextIsCurrent else { return }
            secretKeyHash = chat.keyHash
            if let info = lastUserFullInfo { applyInfoRows(info) }
        }
    }

    /// PeerInfoScreen's openEncryptionKey.
    private func openSecretChatKey() {
        guard contextIsCurrent, let keyHash = secretKeyHash else { return }
        navigationController?.pushViewController(
            SecretChatKeyViewController(keyHash: keyHash, name: customChat.user?.compactDisplayTitle ?? profileTitle()),
            animated: true,
        )
    }

    /// updateBlocked(true) for a person: the sheet asking whether to block them, then the main block list.
    private func confirmBlock() {
        guard contextIsCurrent, presentedViewController == nil, let user = customChat.user else { return }
        let name = user.firstName.isEmpty ? user.lastName : user.firstName
        let sheet = UIAlertController(
            title: nil, message: L10n.telegram("UserInfo.BlockConfirmationTitle", name), preferredStyle: .actionSheet,
        )
        sheet.addAction(UIAlertAction(title: L10n.telegram("UserInfo.BlockActionTitle", name), style: .destructive) {
            [weak self] _ in self?.setBlocked(true)
        })
        sheet.addAction(UIAlertAction(title: L10n.telegram("Common.Cancel"), style: .cancel))
        if traitCollection.horizontalSizeClass == .regular, let popover = sheet.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
        }
        present(sheet, animated: true)
    }

    /// updateBlocked(false): a person after "Unblock …?" with No and Yes; a bot at once, then /start and its chat, as
    /// Telegram restarts it.
    private func confirmUnblock() {
        guard contextIsCurrent, presentedViewController == nil, let user = customChat.user else { return }
        if case .userTypeBot = user.type {
            setBlocked(false) { [weak self] in
                guard let self else { return }
                let chatID = customChat.id
                let client = client
                Task {
                    _ = try? await client.send(TDNativeRequests.sendMessage(
                        chatId: chatID, topicId: nil, replyTo: nil, options: nil, replyMarkup: nil,
                        inputMessageContent: .inputMessageText(TDNativeInputMessageText(
                            text: FormattedText(entities: [], text: "/start"),
                            linkPreviewOptions: nil,
                            clearDraft: false,
                        )),
                    ))
                }
                openChat(targetMessageID: nil)
            }
            return
        }
        let name = [user.firstName, user.lastName].filter { !$0.isEmpty }.joined(separator: " ")
        let alert = UIAlertController(
            title: nil, message: L10n.telegram("UserInfo.UnblockConfirmation", name), preferredStyle: .alert,
        )
        alert.addAction(UIAlertAction(title: L10n.telegram("Common.No"), style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.telegram("Common.Yes"), style: .default) { [weak self] _ in
            self?.setBlocked(false)
        })
        present(alert, animated: true)
    }

    private func setBlocked(_ isBlocked: Bool, completion: (() -> Void)? = nil) {
        guard let user = customChat.user else { return }
        let client = client
        Task { [weak self] in
            do {
                _ = try await client.send(TDNativeRequests.setMessageSenderBlockList(
                    senderId: .messageSenderUser(.init(userId: user.id)), blockList: isBlocked ? .blockListMain : nil,
                ))
            } catch {
                if self?.contextIsCurrent == true { self?.presentChatListActionFailure() }
                return
            }
            guard let self, contextIsCurrent else { return }
            blockedOverride = isBlocked
            if let info = lastUserFullInfo { applyInfoRows(info) }
            completion?()
        }
    }

    /// openReport(.default) for a bot: the report flow for its chat.
    private func reportBot() {
        guard contextIsCurrent, presentedViewController == nil else { return }
        ReportContentViewController
            .present(chatID: customChat.id, isChannel: false, isBot: true, from: self) { [weak self] in
                self?.showInfoToast(L10n.telegram("Report.Succeed"))
            }
    }

    /// openAddBotToGroup: the groups and channels the user manages, then the bot's rights there.
    private func addBotToChat() {
        guard contextIsCurrent, let username = customChat.user?.usernames?.activeUsernames.first else { return }
        TelegramLinkRouter.shared.addBotToChat(username: username, from: self)
    }

    /// openAddPersonContact: the person's name to keep, then addContact without sharing the account's number; the row
    /// goes once they're a contact.
    private func presentAddContact() {
        guard contextIsCurrent, presentedViewController == nil, let user = customChat.user else { return }
        let client = client
        let alert = UIAlertController(title: L10n.telegram("AddContact.Title"), message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = L10n.telegram("UserInfo.FirstNamePlaceholder")
            field.text = user.firstName
            field.autocapitalizationType = .words
        }
        alert.addTextField { field in
            field.placeholder = L10n.telegram("UserInfo.LastNamePlaceholder")
            field.text = user.lastName
            field.autocapitalizationType = .words
        }
        alert.addAction(UIAlertAction(title: L10n.telegram("Common.Cancel"), style: .cancel))
        let done = UIAlertAction(title: L10n.telegram("Common.Done"), style: .default) { [weak self, weak alert] _ in
            let firstName = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let lastName = alert?.textFields?.last?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !firstName.isEmpty || !lastName.isEmpty else { return }
            let contact = ImportedContact(
                firstName: firstName,
                lastName: lastName,
                note: FormattedText(entities: [], text: ""),
                phoneNumber: user.phoneNumber,
            )
            Task { [weak self] in
                let added = await (try? client.addContact(contact: contact, sharePhoneNumber: false, userId: user.id))
                    != nil
                guard let self, contextIsCurrent else { return }
                guard added else {
                    presentChatListActionFailure()
                    return
                }
                addedToContacts = true
                if let info = lastUserFullInfo { applyInfoRows(info) }
                let name = [firstName, lastName].filter { !$0.isEmpty }.joined(separator: " ")
                showInfoToast(L10n.telegram("AddContact.StatusSuccess", name))
            }
        }
        alert.addAction(done)
        alert.preferredAction = done
        present(alert, animated: true)
    }

    /// PeerInfoScreen's openLocation: the business's place on the map, titled with its name.
    private func openBusinessLocation() {
        guard contextIsCurrent, presentedViewController == nil, let business = businessLocation,
              let location = business.location
        else { return }
        let venue = TDNativeVenue(
            location: location, title: profileTitle(), address: business.address, provider: "", id: "", type: "",
        )
        let viewer = LocationViewController(
            subject: LocationViewSubject(venue: venue), client: client, source: TDLib.shared.activeUpdateSource,
        )
        present(viewer.makeNavigationController(), animated: true)
    }

    private func openPersonalChannel() {
        let chatID = personalChannelID
        guard chatID != 0, contextIsCurrent else { return }
        let client = client
        Task { [weak self] in
            guard let chat = await RootVM.shared.getCustomChatForNavigation(from: chatID, client: client),
                  self?.contextIsCurrent == true
            else { return }
            NavigationStorage.shared.push(.customChat(chat))
        }
    }

    private func applyFullInfo(
        bio: String?,
        details: [String],
        status: String?,
        photo: ChatPhoto?,
    ) {
        currentBioText = verificationWarning ?? bio?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        currentDetailTexts = details
        if let status {
            currentStatusText = status
        }
        let photoChanged = hasHydratedFullInfo && currentProfilePhoto?.id != photo?.id
        hasHydratedFullInfo = true
        currentProfilePhoto = photo
        if photoChanged {
            resetAvatarGalleryForMetadataChange()
        }
        scheduleMetadataRender()
    }

    private func resetAvatarGalleryForMetadataChange() {
        avatarMetadataGeneration &+= 1
        avatarHistoryTask?.cancel()
        avatarReconciliationTask?.cancel()
        avatarHistoryTask = nil
        avatarHistoryRequestID = nil
        avatarReconciliationTask = nil
        avatarReconciliationRequestID = nil
        if avatarGalleryClient != nil {
            reconcileActiveAvatarGallery()
            return
        }
        adoptAvatarHistory(nil)
    }

    /// Telegram (AvatarGalleryController, reconcileItems) replaces the open gallery's list once the full one arrives
    /// and keeps showing the same photo when it is still listed.
    private func reconcileActiveAvatarGallery() {
        guard let activeAvatarGallery, let client = avatarGalleryClient else { return }
        let generation = avatarMetadataGeneration
        let requestID = UUID()
        avatarReconciliationRequestID = requestID
        avatarReconciliationTask = Task { [weak self, weak activeAvatarGallery] in
            guard let self else { return }
            defer {
                if avatarReconciliationRequestID == requestID {
                    avatarReconciliationRequestID = nil
                    avatarReconciliationTask = nil
                }
            }
            guard let activeAvatarGallery else { return }
            do {
                let payload = try await loadAvatarGalleryPayload(client: client)
                guard !Task.isCancelled,
                      avatarGalleryClient?.id == client.id,
                      avatarMetadataGeneration == generation,
                      avatarReconciliationRequestID == requestID,
                      self.activeAvatarGallery === activeAvatarGallery
                else { return }
                adoptAvatarHistory(payload)
                avatarGalleryListLoaded = true
                if payload.items.isEmpty {
                    activeAvatarGallery.onRequestMoreItems = nil
                    activeAvatarGallery.reconcileItems([], totalCount: 0)
                    self.activeAvatarGallery = nil
                    return
                }
                activeAvatarGallery.onRequestMoreItems = payload.hasHistory
                    ? { [weak self] in self?.loadMoreAvatarHistory() }
                    : nil
                activeAvatarGallery.reconcileItems(payload.items, totalCount: payload.totalCount)
            } catch {
                guard !Task.isCancelled,
                      avatarMetadataGeneration == generation,
                      avatarReconciliationRequestID == requestID,
                      self.activeAvatarGallery === activeAvatarGallery
                else { return }
                activeAvatarGallery.onRequestMoreItems = { [weak self] in
                    self?.resetAvatarGalleryForMetadataChange()
                }
                activeAvatarGallery.showMoreItemsRetry()
            }
        }
    }

    private func adoptAvatarHistory(_ payload: AvatarGalleryPayload?) {
        avatarHistoryRawOffset = payload?.historyRawOffset ?? 0
        avatarHistoryTotalCount = payload?.historyTotalCount ?? 0
        avatarHistoryExtraPhotoCount = payload?.extraPhotoCount ?? 0
        avatarHistoryKnownPhotoIDs = Set(payload?.items.map(\.id) ?? [])
        avatarHistoryTrailingPhotoID = payload?.trailingPhotoID
        avatarHistoryUserID = payload?.userID
        avatarHistoryChatID = payload?.chatID
        avatarHistoryNextMessageID = payload?.nextMessageID ?? 0
    }

    private func scheduleMetadataRender() {
        guard !metadataRenderScheduled else { return }
        metadataRenderScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            metadataRenderScheduled = false
            renderMetadata()
        }
    }

    private func renderMetadata() {
        guard !clientOwnerRetired else { return }
        applyProfileTitle()
        statusLabel.text = displayedStatusText
        statusLabel.textColor = currentStatusIsOnline ? .systemGreen : .secondaryLabel
        statusLabel.isHidden = currentStatusText.isEmpty || isAvatarExpanded
        bioLabel.text = currentBioText
        bioLabel.isHidden = currentBioText.isEmpty
        detailsLabel.text = currentDetailTexts.joined(separator: " · ")
        detailsLabel.isHidden = currentDetailTexts.isEmpty
        if isAvatarExpanded {
            expandedNameView.configure(
                title: profileTitle(),
                status: currentStatusText.isEmpty ? nil : displayedStatusText,
            )
        }
        applyProfileColor()
        updateHeaderCollapse()
        avatarView.configure(
            file: displayedAvatarFile,
            minithumbnail: displayedAvatarMinithumbnail,
            placeholder: customChat.telegramAvatarPlaceholder,
            usesPeerPhotoForSavedMessages: isSelfProfile,
            accountID: accountID,
            accountUserID: accountUserID,
            client: client,
        )
        renderedAvatarItemID = displayedAvatarItemID
        renderedAvatarFileID = displayedAvatarFile?.id
        avatarView.accessibilityLabel = L10n.betterTG("Accessibility.ProfilePhotoOf", profileTitle())
        updateHeaderVideo()
        updateStoryRing()
        updateActionAvailability()
        view.setNeedsLayout()
    }

    /// The photo inside a story ring, times the header's collapse; the ring follows the collapse.
    private func applyAvatarTransform() {
        let ringScale = storyRingView.style == nil ? 1 : StoryAvatarRingView.avatarScale(diameter: 96, lineWidth: 3)
        let scale = ringScale * headerCollapseScale
        avatarView.transform = CGAffineTransform(scaleX: scale, y: scale)
        storyRingView.transform = CGAffineTransform(scaleX: headerCollapseScale, y: headerCollapseScale)
    }

    private func updateStoryRing() {
        let style = storyRingStyle
        storyRingView.style = style
        applyAvatarTransform()
        avatarTapGesture.isEnabled = avatarGalleryIsAvailable || style != nil
        avatarView.accessibilityHint =
            if style != nil {
                L10n.betterTG("Accessibility.OpenStoriesHint")
            } else if avatarGalleryIsAvailable {
                L10n.betterTG("Accessibility.OpenProfilePhotosHint")
            } else {
                nil
            }
        avatarView.accessibilityTraits = avatarTapGesture.isEnabled ? [.button, .image] : .image
    }

    private func openStories() -> Bool {
        guard storyRingStyle != nil, contextIsCurrent, presentedViewController == nil else { return false }
        StoryViewerController.present(
            .activeStories(chatIDs: [customChat.id], initialChatID: customChat.id),
            client: client,
            from: self,
            sourceView: avatarView,
            sourceIsAvatar: true,
        )
        return true
    }

    private func updateActionAvailability() {
        messageActionButton.isHidden = isSelfProfile
        let verification = customChat.user?.verificationStatus
        openAppButton.isHidden = isSelfProfile || customChat.bot?.hasMainWebApp != true
            || verification?.isFake == true || verification?.isScam == true
        #if DEBUG
            if Self.probeShowsOpenApp, !isSelfProfile { openAppButton.isHidden = false }
        #endif
        // Telegram's Mute and More act on the whole chat; a topic's profile and Saved Messages have their own.
        moreActionButton.isHidden = isSelfProfile || topic != nil
        // PeerInfoHeaderNode gives My Profile no buttons at all.
        searchActionButton.isHidden = isMyProfile
        membersActionButton.isHidden =
            switch customChat.type {
            case .group:
                false
            case .supergroup:
                !currentSupergroupCanGetMembers
            case .bot,
                 .user:
                true
            }
        // Telegram lists a group's or channel's administrators only to its owner and admins (`PeerInfoProfileItems`:
        // `channel.adminRights != nil || isCreator`).
        let memberStatus: ChatMemberStatus? =
            switch customChat.type {
            case .group(let group): group.status
            case .supergroup(let group): group.status
            case .bot,
                 .user: nil
            }
        administratorsActionButton.isHidden =
            switch memberStatus {
            case .chatMemberStatusAdministrator?: false
            case .chatMemberStatusCreator(let creator)?: !creator.isMember
            default: true
            }
        // A row whose buttons are all hidden (My Profile) takes no room.
        actionStack.isHidden = actionStack.arrangedSubviews.allSatisfy(\.isHidden)
        (actionStack.superview as? UIStackView)?.setCustomSpacing(
            actionStack.isHidden ? 20 : UIStackView.spacingUseDefault, after: detailsLabel,
        )
        let canEdit =
            if let user = customChat.user {
                // A contact's name and notes are the account's to edit, as PeerInfoScreen's edit mode for one.
                user
                    .id == accountUserID ||
                    (user.isContact && {
                        if case .userTypeRegular = user.type {
                            true
                        } else {
                            false
                        }
                    }())
            } else {
                // Telegram's edit mode is the owner's and the admins' (PeerInfoScreen `canEditPeerInfo` and the
                // management items); the name fields need Change Info.
                infoPermission.canChangeInfo || isChatAdministrator
            }
        canEditProfile = canEdit
        updateRightBarItems()
    }

    /// Edit for whoever may edit, and on the Gifts pane PeerInfoScreen's sort button, which opens
    /// PeerInfoScreenDisplayGiftsContextMenu. Telegram shows it while the pane is expanded; BetterTG's profile
    /// scrolls as one list, so it shows while Gifts is the pane.
    private func updateRightBarItems() {
        guard selectedMessageIDs == nil, selectedPostIDs == nil, !isReorderingPosts, !isReorderingGifts else { return }
        var items = [UIBarButtonItem]()
        if canEditProfile {
            items.append(UIBarButtonItem.telegramEdit(target: self, action: #selector(editPressed)))
        }
        if currentSharedTab == .gifts, giftsPane != nil {
            items.append(giftsFilterItem)
        }
        if currentSharedTab == .media {
            items.append(mediaOptionsItem)
        }
        if currentSharedTab == .savedChats {
            items.append(savedMessagesModeItem)
        }
        navigationItem.rightBarButtonItems = items
    }

    /// The Chats pane's More (PeerInfoScreen's `.more` on `.savedMessagesChats`): View as Messages goes back to the
    /// Saved Messages chat below, or puts it in this screen's place.
    private func openSavedMessagesModeMenu() {
        guard contextIsCurrent, currentSharedTab == .savedChats,
              let source = savedMessagesModeItem.telegramChromeView else { return }
        let accountID = accountID
        let actions = SavedMessagesViewMode.menuActions(
            viewsAsChats: SavedMessagesViewMode.viewsAsChats(accountID: accountID),
            viewAsChats: { SavedMessagesViewMode.setViewsAsChats(true, accountID: accountID) },
            viewAsMessages: { [weak self] in
                SavedMessagesViewMode.setViewsAsChats(false, accountID: accountID)
                self?.showSavedMessagesAsMessages()
            },
        )
        presentTelegramContextMenu(sourceView: source, actions: actions, presentationStyle: .sourceMorph)
    }

    private func showSavedMessagesAsMessages() {
        guard let navigationController,
              let index = navigationController.viewControllers.firstIndex(where: { $0 === self }) else { return }
        if let chat = navigationController.viewControllers.last(where: {
            ($0 as? ChatViewController).map { $0.location.chatID == customChat.id && $0.location.topic == nil }
                == true
        }) {
            navigationController.popToViewController(chat, animated: false)
            return
        }
        var stack = navigationController.viewControllers
        stack[index] = ChatViewController(customChat: customChat)
        navigationController.setViewControllers(stack, animated: false)
    }

    /// PeerInfoScreenDisplayMediaGalleryContextMenu for photos and videos: Zoom In and Zoom Out, which step the grid
    /// between 2 and 12 to a row with the menu open and dim at either end, Show Calendar outside a topic, then, when
    /// the chat has both, Show Photos and Show Videos, each checked while shown; turning one off leaves the other.
    private func openMediaOptionsMenu() {
        guard contextIsCurrent, currentSharedTab == .media, mediaOptionsTask == nil,
              let source = mediaOptionsItem.telegramChromeView else { return }
        let client = client
        let chatID = customChat.id
        let topic = topic
        mediaOptionsTask = Task { [weak self] in
            async let photos = try? client.getChatMessageCount(
                chatId: chatID, topicId: topic, filter: .searchMessagesFilterPhoto, returnLocal: false,
            )
            async let videos = try? client.getChatMessageCount(
                chatId: chatID, topicId: topic, filter: .searchMessagesFilterVideo, returnLocal: false,
            )
            let counts = await Self.probedMediaCounts(photos?.count ?? 0, videos?.count ?? 0)
            guard let self else { return }
            mediaOptionsTask = nil
            guard contextIsCurrent, currentSharedTab == .media else { return }
            presentTelegramContextMenu(
                sourceView: source,
                actions: mediaOptionsActions(showsKinds: counts.0 > 0 && counts.1 > 0),
                presentationStyle: .sourceMorph,
            )
        }
    }

    private func mediaOptionsActions(showsKinds: Bool) -> [TelegramContextMenuAction] {
        var zoomIn = TelegramContextMenuAction(
            title: L10n.telegram("SharedMedia.ZoomIn"),
            image: UIImage(systemName: "plus.magnifyingglass"),
        ) { [weak self] in self?.zoomMedia(by: -1) }
        zoomIn.keepsMenuOpen = true
        zoomIn.selectableUpdates = mediaColumnsSubject.map { $0 > 2 }.removeDuplicates().eraseToAnyPublisher()
        var zoomOut = TelegramContextMenuAction(
            title: L10n.telegram("SharedMedia.ZoomOut"),
            image: UIImage(systemName: "minus.magnifyingglass"),
        ) { [weak self] in self?.zoomMedia(by: 1) }
        zoomOut.keepsMenuOpen = true
        zoomOut.selectableUpdates = mediaColumnsSubject.map { $0 < 12 }.removeDuplicates().eraseToAnyPublisher()
        var actions = [zoomIn, zoomOut]
        // The pane's calendar: TDLib has none for a forum topic or a message thread.
        if topic == nil {
            actions.append(TelegramContextMenuAction(
                title: L10n.telegram("SharedMedia.ShowCalendar"),
                image: UIImage(systemName: "calendar"),
            ) { [weak self] in self?.openMediaCalendar() })
        }
        guard showsKinds else { return actions }
        let showsPhotos = mediaContentType != .video
        let showsVideos = mediaContentType != .photo
        let check = UIImage(systemName: "checkmark")
        actions.append(TelegramContextMenuAction(
            title: L10n.telegram("SharedMedia.ShowPhotos"),
            image: showsPhotos ? check : UIImage(),
            startsNewSection: true,
        ) { [weak self] in
            self?.toggleMediaKind(.photo)
        })
        actions.append(TelegramContextMenuAction(
            title: L10n.telegram("SharedMedia.ShowVideos"),
            image: showsVideos ? check : UIImage(),
        ) { [weak self] in
            self?.toggleMediaKind(.video)
        })
        return actions
    }

    /// The month and year of the first item (a message or a post) at the top of the pane, for the fast scroller.
    private func topMediaMonth() -> (text: String, order: Int)? {
        let top = collectionView.contentOffset.y + collectionView.safeAreaInsets.top
        let stories = currentSharedTab.isStories
        func date(_ id: Int64) -> Int? {
            stories ? postsByID[id]?.date : messagesByID[id]?.date
        }
        let visible = collectionView.indexPathsForVisibleItems.sorted()
        let indexPath = visible.first { indexPath in
            (collectionView.layoutAttributesForItem(at: indexPath)?.frame.maxY ?? 0) > top
                && dataSource.itemIdentifier(for: indexPath).flatMap(date) != nil
        }
        guard let indexPath, let id = dataSource.itemIdentifier(for: indexPath), let unixTime = date(id) else {
            return nil
        }
        let parts = Calendar.current.dateComponents(
            [.year, .month], from: Date(timeIntervalSince1970: TimeInterval(unixTime)),
        )
        let year = parts.year ?? 2000
        let month = parts.month ?? 1
        return (L10n.telegram("Time.MonthOfYear_m\(month)", String(year)), year * 12 + month)
    }

    /// displaySharedMediaFastScrollingTooltip: the first time the media's scroller is dragged, where the pane has a
    /// calendar, "Tap on this icon for calendar view" points at the More button that holds Show Calendar.
    private func showMediaCalendarTooltipIfNeeded() {
        let key = "SharedMediaCalendarTooltipShown"
        guard topic == nil, currentSharedTab == .media, !UserDefaults.standard.bool(forKey: key),
              let source = mediaOptionsItem.telegramChromeView, let window = view.window else { return }
        UserDefaults.standard.set(true, forKey: key)
        TelegramTextTooltipView.show(
            L10n.telegram("SharedMedia.CalendarTooltip"),
            source: source.convert(source.bounds, to: window).insetBy(dx: 0, dy: 5),
            in: window,
            topInset: window.safeAreaInsets.top,
            duration: 4,
        )
    }

    /// PeerInfoScreen.openMediaCalendar: CalendarMessageScreen at the top visible item's month, its circles the kinds
    /// the pane shows, and only days with media chosen; a day scrolls the grid to its media.
    private func openMediaCalendar() {
        guard contextIsCurrent, currentSharedTab == .media, presentedViewController == nil,
              let filter = effectiveSharedFilter else { return }
        let topID = collectionView.indexPathsForVisibleItems.min().flatMap { dataSource.itemIdentifier(for: $0) }
        let topDate = topID.flatMap { messagesByID[$0] }.map { Date(timeIntervalSince1970: TimeInterval($0.date)) }
        let picker = ChatMediaCalendarViewController(
            chatID: customChat.id,
            topic: topic,
            client: client,
            initialDate: topDate ?? Date(),
            filter: filter,
            selectsEmptyDays: false,
        ) { [weak self] day in self?.scrollMedia(to: day) }
        // The day's preview: the chat at its first photo or video, unread messages kept unread, and View in Chat.
        let customChat = customChat
        picker.previewDay = { [weak self, weak picker] _, message in
            guard let message else { return nil }
            let preview = ChatViewController(
                customChat: customChat, presentationMode: .contextPreview, targetMessageID: message.id,
            )
            let viewInChat = TelegramContextMenuAction(
                title: L10n.telegram("SharedMedia.ViewInChat"),
                image: UIImage(systemName: "bubble.left"),
            ) { [weak self, weak picker] in
                picker?.dismiss(animated: true) { self?.onOpenMessage?(message.id) }
            }
            return (preview, [viewInChat])
        }
        let navigation = UINavigationController(rootViewController: picker)
        // The months scroll in a turned scroll view, which a sheet's pull to dismiss would take over.
        navigation.isModalInPresentation = true
        navigation.sheetPresentationController?.detents = [.large()]
        present(navigation, animated: true)
    }

    /// PeerInfoVisualMediaPaneNode.scrollToItem: the grid reads its pages on to the chosen day and puts the day's
    /// newest photo or video in view.
    private func scrollMedia(to day: Date) {
        mediaJumpTask?.cancel()
        guard let end = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: day))
        else { return }
        let endTimestamp = Int(end.timeIntervalSince1970)
        mediaJumpTask = Task { [weak self] in
            for _ in 0..<100 {
                guard let self, !Task.isCancelled, contextIsCurrent, currentSharedTab == .media else { return }
                if let target = sortedSharedMessages.first(where: { $0.date < endTimestamp }),
                   let indexPath = dataSource.indexPath(for: target.id)
                {
                    collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: true)
                    mediaJumpTask = nil
                    return
                }
                guard hasMore, historyError == nil else { break }
                if historyTask == nil { loadMore() }
                guard let task = historyTask else { break }
                await task.value
                // The page's snapshot lands on the next turn of the main loop.
                await Task.yield()
            }
            self?.mediaJumpTask = nil
        }
    }

    /// SparseItemGrid's zoom levels from 12 to 2 to a row: a negative step zooms in, to fewer and larger tiles.
    private func zoomMedia(by step: Int) {
        let columns = min(12, max(2, mediaColumns + step))
        guard columns != mediaColumns, currentSharedTab == .media else { return }
        mediaColumns = columns
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.25) {
            self.collectionView.collectionViewLayout.invalidateLayout()
            self.collectionView.layoutIfNeeded()
        }
    }

    /// Show Photos or Show Videos: turning off the only kind shown keeps it; turning one of both off leaves the other.
    private func toggleMediaKind(_ kind: MediaContentType) {
        let type: MediaContentType =
            switch (mediaContentType, kind) {
            case (.photoOrVideo, .photo): .video
            case (.photoOrVideo, _): .photo
            case (.photo, .video),
                 (.video, .photo): .photoOrVideo
            default: mediaContentType
            }
        setMediaContentType(type)
    }

    /// PeerInfoVisualMediaPaneNode.updateContentType: the pane reads its messages again for the kinds it shows.
    private func setMediaContentType(_ type: MediaContentType) {
        guard type != mediaContentType, currentSharedTab == .media else { return }
        mediaContentType = type
        tabChanged()
    }

    private func openGiftsFilterMenu() {
        guard contextIsCurrent, currentSharedTab == .gifts, let giftsPane,
              let source = giftsFilterItem.telegramChromeView else { return }
        var filters = giftsPane.filterMenuActions(hasVisibility: isMyProfile)
        // PeerInfoScreenDisplayGiftsContextMenu's items above the sort: in All Gifts, Add Collection; in a collection,
        // Add Gifts and Delete Collection, then Share for a profile with a username.
        var management = [TelegramContextMenuAction]()
        if isMyProfile {
            if let id = giftsPane.selectedCollectionID {
                management.append(TelegramContextMenuAction(
                    title: L10n.telegram("PeerInfo.Gifts.AddGifts"),
                    image: UIImage(systemName: "plus.square.on.square"),
                ) { [weak self] in self?.presentAddGifts(toCollection: id) })
                management.append(TelegramContextMenuAction(
                    title: L10n.telegram("PeerInfo.Gifts.DeleteCollection"),
                    image: UIImage(systemName: "trash"),
                    isDestructive: true,
                ) { [weak self] in self?.confirmDeleteGiftCollection(id) })
            } else {
                management.append(TelegramContextMenuAction(
                    title: L10n.telegram("PeerInfo.Gifts.AddCollection"),
                    image: UIImage(systemName: "folder.badge.plus"),
                ) { [weak self] in self?.presentCreateGiftCollection(giftIDs: []) })
            }
        }
        if isMyProfile, giftsPane.canReorder {
            management.insert(giftsReorderAction(), at: min(1, management.count))
        }
        if let id = giftsPane.selectedCollectionID, var share = shareGiftCollectionAction(id) {
            share.startsNewSection = !management.isEmpty
            management.append(share)
        }
        if !management.isEmpty, !filters.isEmpty { filters[0].startsNewSection = true }
        let actions = management + filters
        presentTelegramContextMenu(sourceView: source, actions: actions, presentationStyle: .sourceMorph)
    }

    private func configureSharedMessageRefresh() {
        sharedMessageRefresh?.stop()
        sharedMessageRefresh = nil
        // Groups lists chats, which no message refresh covers.
        guard let filter = effectiveSharedFilter else { return }
        let source = restorationIdentity.origin
        let tab = currentSharedTab
        let client = client
        let chatID = customChat.id
        let topic = topic
        let refresh = PeerProfileSharedMessageRefresh(
            source: source,
            location: ChatLocation(accountID: accountID, chatID: chatID, clientID: client.id, topic: topic),
            tab: tab, seedIDs: sortedSharedMessages.map(\.id),
            visibleIDs: [restoredViewport?.messageID].compactMap(\.self),
            accepts: { [weak self] in
                guard let self else { return false }
                return contextIsCurrent && restorationIdentity.readySource == source
                    && TDLib.shared.activeAccount?.userID == accountUserID && currentSharedTab == tab
                    && chatListActionOwnerIsAttached
            },
            canStart: { [weak self] in self?.restoredViewport == nil },
            read: { try await client.getMessage(chatId: chatID, messageId: $0) },
            searchMembership: { messageID in
                // Offset -1 starts the page at the message itself, so it is returned if the tab's filter matches.
                try await client.searchChatMessages(
                    chatId: chatID, filter: filter, fromMessageId: messageID, limit: 2, offset: -1, query: "",
                    senderId: nil, topicId: topic,
                )
                .messages
                .contains { $0.id == messageID }
            },
            includes: Self.mediaIncludes(tab: tab, contentType: mediaContentType),
        )
        refresh.onChange = { [weak self, weak refresh] change in
            guard let self, let refresh, sharedMessageRefresh === refresh else { return }
            switch change {
            case .quarantine(let ids): revokeSharedMessages(ids)
            case .message(let message): messagesByID[message.id] = message
            case .remove(let id):
                if messagesByID.removeValue(forKey: id) != nil, let total = sharedTotalMessageCount {
                    sharedTotalMessageCount = max(messagesByID.count, total - 1)
                }
            case .retry: break
            }
            scheduleSharedSnapshot()
        }
        sharedMessageRefresh = refresh
    }

    private func resumeSharedHistoryIfNeeded() {
        if currentSharedTab == .savedChats {
            if savedChatsPane?.items.isEmpty != false, historyError == nil { loadMore() }
            return
        }
        if currentSharedTab == .members {
            if membersPane?.rows.isEmpty != false, historyError == nil { loadMore() }
            return
        }
        if currentSharedTab == .groupsInCommon {
            if groupsInCommon.isEmpty, historyError == nil { loadMore() }
            return
        }
        if currentSharedTab.isSimilar {
            if !similarLoaded, historyError == nil { loadMore() }
            return
        }
        sharedMessageRefresh?.resume(
            needsPage: messagesByID.isEmpty || historyRequest.needsResume,
            hasError: historyError != nil,
            loadPage: { loadMore() },
        )
    }

    /// `closesGallery` ends the open gallery and Picture in Picture of this context. Otherwise (an edit or an
    /// unconfirmed delete the refresh re-reads) only the affected items are covered until their revision is admitted:
    /// the gallery keeps their pages, and Picture in Picture closes only when it shows one of them.
    private func revokeSharedMessages(_ ids: Set<Int64>, closesGallery: Bool = false) {
        guard !ids.isEmpty else { return }
        mediaRevealSession?.revoke(messageIDs: ids)
        // Revoked permits cannot escape through retained PiP or a transition snapshot.
        if let mediaPlaybackContext {
            GalleryPictureInPictureCoordinator.shared.contextWasRevoked(
                mediaPlaybackContext, messageIDs: closesGallery ? nil : ids, revokeContext: false,
            )
        }
        if closesGallery, let gallery = activeMediaGallery {
            activeMediaGallery = nil
            gallery.invalidateForContextChange(revokePlaybackContext: false, completion: {})
        }
        for path in collectionView.indexPathsForVisibleItems {
            guard let id = dataSource.itemIdentifier(for: path), ids.contains(id),
                  let cell = collectionView.cellForItem(at: path) else { continue }
            cell.prepareForReuse()
            cell.contentView.isHidden = true
            cell.accessibilityElementsHidden = true
            cell.accessibilityLabel = L10n.betterTG("Profile.LoadingMessage")
        }
        scheduleSharedSnapshot()
    }

    private func scheduleSharedSnapshot() {
        guard !sharedSnapshotScheduled else { return }
        sharedSnapshotScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            sharedSnapshotScheduled = false
            guard !clientOwnerRetired, isViewLoaded else { return }
            applySnapshot(animated: false)
        }
    }

    private func loadProfileInfo() {
        fullInfoGeneration &+= 1
        let generation = fullInfoGeneration
        infoTask?.cancel()
        infoTask = Task { [weak self] in
            guard let self else { return }
            do {
                switch customChat.type {
                case .bot(let user),
                     .user(let user):
                    let info = try await client.getUserFullInfo(userId: user.id)
                    guard !Task.isCancelled,
                          contextIsCurrent,
                          fullInfoGeneration == generation
                    else { return }
                    applyUserFullInfo(info, user: user)
                case .group(let group):
                    let info = try await client.getBasicGroupFullInfo(basicGroupId: group.id)
                    guard !Task.isCancelled,
                          contextIsCurrent,
                          fullInfoGeneration == generation
                    else { return }
                    currentBasicGroupMembers = info.members
                    membersInfoLoaded = true
                    updateSharedTabAvailability()
                    applyFullInfo(bio: info.description, details: [], status: nil, photo: info.photo)
                case .supergroup(let group):
                    let info = try await client.getSupergroupFullInfo(supergroupId: group.id)
                    guard !Task.isCancelled,
                          contextIsCurrent,
                          fullInfoGeneration == generation
                    else { return }
                    currentSupergroupCanGetMembers = info.canGetMembers
                    currentCanGetStatistics = info.canGetStatistics
                    currentSupergroupMemberCount = info.memberCount
                    membersInfoLoaded = true
                    applyGiftCount(info.giftCount)
                    updateSharedTabAvailability()
                    loadTopicLink()
                    applyFullInfo(
                        bio: info.description,
                        details: group.usernames?.activeUsernames.map { "@\($0)" } ?? [],
                        status: info.memberCount > 0
                            ? Self.memberCountText(info.memberCount, isChannel: group.isChannel)
                            : nil,
                        photo: info.photo,
                    )
                }
                if fullInfoGeneration == generation {
                    infoTask = nil
                }
            } catch {
                guard !Task.isCancelled,
                      contextIsCurrent,
                      fullInfoGeneration == generation
                else { return }
                infoTask = nil
                // Without the user's full info the common groups are unknown, and the other panes go on without them.
                if groupsInCommonCount == nil {
                    groupsInCommonCount = 0
                    updateSharedTabAvailability()
                }
                if !membersInfoLoaded {
                    membersInfoLoaded = true
                    updateSharedTabAvailability()
                }
                if giftCount == nil { applyGiftCount(0) }
            }
        }
    }

    private func loadMore() {
        // Before the counts arrive only a restored pane reads; afterwards only a pane with content does.
        guard availableSharedTabs?.contains(currentSharedTab) ?? (restoration != nil) else { return }
        guard let filter = effectiveSharedFilter else {
            if currentSharedTab == .savedChats {
                guard contextIsCurrent, let savedChatsPane else { return }
                savedChatsPane.loadMore()
                if savedChatsPane.items.isEmpty { applySnapshot() }
            } else if currentSharedTab == .members {
                guard restoredViewport == nil, contextIsCurrent, let membersPane else { return }
                historyError = nil
                membersPane.loadMore()
                if membersPane.rows.isEmpty { applySnapshot() }
            } else if currentSharedTab.isSimilar {
                loadSimilar()
            } else if currentSharedTab.isStories {
                loadMorePosts()
            } else if currentSharedTab == .gifts {
                guard restoredViewport == nil, contextIsCurrent, let giftsPane else { return }
                historyError = nil
                giftsPane.loadMore()
                if giftsPane.items.isEmpty { applySnapshot() }
            } else {
                loadMoreGroupsInCommon()
            }
            return
        }
        guard restoredViewport == nil, historyTask == nil, hasMore, contextIsCurrent,
              let refresh = sharedMessageRefresh, let readToken = refresh.beginPage() else { return }
        let fromMessageID = oldestMessageID ?? 0
        let requestedTab = currentSharedTab
        let requestID = historyRequest.begin()
        historyError = nil
        historyTask = Task { [weak self] in
            guard let self else {
                refresh.finishPage()
                return
            }
            guard !Task.isCancelled, refresh.canRead, sharedMessageRefresh === refresh else {
                if historyRequest.finish(requestID) { historyTask = nil }
                refresh.finishPage()
                return
            }
            do {
                let result = try await client.searchChatMessages(
                    chatId: customChat.id,
                    filter: filter,
                    fromMessageId: fromMessageID,
                    limit: 30,
                    offset: 0,
                    query: "",
                    senderId: nil,
                    topicId: topic,
                )
                guard !Task.isCancelled,
                      contextIsCurrent, refresh.canRead,
                      currentSharedTab == requestedTab, sharedMessageRefresh === refresh
                else {
                    if historyRequest.finish(requestID) {
                        historyTask = nil
                        refresh.finishPage()
                    }
                    return
                }
                guard historyRequest.finish(requestID, settled: true) else { return }
                let messages = result.messages
                let nextCursor = messages.last?.id
                refresh.acceptPage(messages, token: readToken).install(into: &messagesByID)
                sharedTotalMessageCount = max(messagesByID.count, result.totalCount)
                oldestMessageID = nextCursor
                hasMore = !messages.isEmpty && (fromMessageID == 0 || nextCursor != fromMessageID)
                historyError = nil
                historyTask = nil
                applySnapshot()
            } catch is CancellationError {
                guard historyRequest.finish(requestID) else { return }
                refresh.finishPage()
                historyTask = nil
                guard contextIsCurrent, currentSharedTab == requestedTab,
                      sharedMessageRefresh === refresh else { return }
                applySnapshot()
            } catch {
                guard historyRequest.finish(
                    requestID,
                    settled: !Task.isCancelled && refresh.canRead && sharedMessageRefresh === refresh,
                )
                else { return }
                refresh.finishPage()
                historyTask = nil
                guard !Task.isCancelled, refresh.canRead, sharedMessageRefresh === refresh else { return }
                historyError = requestedTab.loadFailedText
                activeMediaGallery?.allowMoreMessagesRetry()
                applySnapshot()
            }
        }
        if messagesByID.isEmpty {
            applySnapshot()
        }
    }

    private func applySnapshot(animated: Bool = true, completion: (() -> Void)? = nil) {
        if currentSharedTab == .savedChats {
            let items = savedChatsPane?.items ?? []
            let existing = Set(dataSource.snapshot().itemIdentifiers)
            var snapshot = NSDiffableDataSourceSnapshot<Section, Int64>()
            snapshot.appendSections([.messages])
            snapshot.appendItems(items)
            // A sublist's new last message or pin comes under the same ID.
            snapshot.reconfigureItems(items.filter(existing.contains))
            dataSource.apply(snapshot, animatingDifferences: animated) { completion?() }
            updateEmptyBackground(isEmpty: items.isEmpty, isLoading: savedChatsPane?.isLoading ?? true)
            return
        }
        if currentSharedTab == .members {
            applyMembersSnapshot(animated: animated, completion: completion)
            return
        }
        if currentSharedTab == .groupsInCommon {
            applyGroupsSnapshot(animated: animated, completion: completion)
            return
        }
        if currentSharedTab.isSimilar {
            applySimilarSnapshot(animated: animated, completion: completion)
            return
        }
        if currentSharedTab == .gifts {
            let items = giftsPane?.items ?? []
            let existing = Set(dataSource.snapshot().itemIdentifiers)
            var snapshot = NSDiffableDataSourceSnapshot<Section, Int64>()
            snapshot.appendSections([.messages])
            snapshot.appendItems(items)
            snapshot.reconfigureItems(items.filter(existing.contains))
            dataSource.apply(snapshot, animatingDifferences: animated) { [weak self] in
                // A header kept from Posts still shows the albums until it is told the collections.
                guard let self else { return }
                for view in collectionView
                    .visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionHeader)
                {
                    configureGiftCollectionTabs(view as? StoryAlbumTabsView)
                }
                completion?()
            }
            updateEmptyBackground(isEmpty: items.isEmpty, isLoading: giftsPane?.isLoading ?? true)
            return
        }
        if currentSharedTab.isStories {
            var snapshot = NSDiffableDataSourceSnapshot<Section, Int64>()
            snapshot.appendSections([.messages])
            snapshot.appendItems(posts)
            // A pin that changes redraws its tile.
            let shown = Set(dataSource.snapshot().itemIdentifiers)
            snapshot.reconfigureItems(posts.filter(shown.contains))
            dataSource.apply(snapshot, animatingDifferences: animated) { [weak self] in
                // A header kept from Gifts still shows the collections until it is told the albums.
                if let self, showsAlbumTabs { configureAlbumTabs(albumTabsView) }
                completion?()
            }
            updateEmptyBackground(isEmpty: posts.isEmpty, isLoading: postsTask != nil)
            return
        }
        let messages = sortedSharedMessages
        // Revoke accepted same-ID revisions before either grid cells or the gallery can use old pixels.
        let admitted = messages.filter { sharedMessageRefresh?.allows($0.id) == true }
        mediaRevealSession?.reconcile(admitted)
        let existingIDs = Set(dataSource.snapshot().itemIdentifiers)
        var snapshot = NSDiffableDataSourceSnapshot<Section, Int64>()
        snapshot.appendSections([.messages])
        snapshot.appendItems(messages.map(\.id))
        let readiness = Dictionary(uniqueKeysWithValues: messages.map { (
            $0.id,
            sharedMessageRefresh?.allows($0.id) == true,
        ) })
        let existing = messages.map(\.id).filter(existingIDs.contains)
        let changedKinds = currentSharedTab.isGrid
            ? existing.filter { sharedCellReadiness[$0] != readiness[$0] }
            : []
        let signatures = Dictionary(uniqueKeysWithValues: messages.map { message in
            (message.id, SharedCellSignature(message: message, ready: readiness[message.id] == true))
        })
        snapshot.reloadItems(changedKinds)
        snapshot.reconfigureItems(existing.filter { id in
            !changedKinds.contains(id) && sharedCellSignatures[id] != signatures[id]
        })
        sharedCellReadiness = readiness
        sharedCellSignatures = signatures
        let viewport = restoredViewport == nil
            ? PeerProfileViewport.capture(collectionView, messageID: { dataSource.itemIdentifier(for: $0) })
            : nil
        sharedViewportGeneration &+= 1
        let generation = sharedViewportGeneration
        dataSource.apply(snapshot, animatingDifferences: animated) { [weak self] in
            guard let self, !clientOwnerRetired else { return }
            if sharedViewportGeneration == generation, let viewport {
                _ = viewport.restore(collectionView, indexPath: { self.dataSource.indexPath(for: $0) })
            }
            completion?()
        }
        if currentSharedTab == .media {
            // Items the refresh re-reads keep their gallery pages, covered, until their revision is admitted.
            activeMediaGallery?.updateMessages(
                messages,
                pendingRevisionIDs: Set(messages.lazy.filter { readiness[$0.id] != true }.map(\.id)),
            )
            activeMediaGallery?.updateTotalMessageCount(sharedTotalMessageCount)
        }
        updateEmptyBackground(isEmpty: messages.isEmpty, isLoading: historyTask != nil)
    }

    /// The pane's empty, loading or retry text. A profile without any pane shows nothing, as Telegram does.
    private func updateEmptyBackground(isEmpty: Bool, isLoading: Bool) {
        guard isEmpty, availableSharedTabs?.isEmpty != true else {
            collectionView.backgroundView = nil
            return
        }
        if currentSharedTab == .gifts, historyError == nil, !isLoading, let giftsPane, giftsPane.isFiltered {
            // GiftsListView centres it in the pane under the header and tabs, which the list's top inset holds.
            collectionView.backgroundView = nil
            collectionView.backgroundView = TopInsetBackgroundView(
                content: GiftsNoResultsView { [weak giftsPane] in giftsPane?.resetFilter() },
                topInset: collectionView.adjustedContentInset.top
                    + (giftsPane.showsCollectionTabs(canManage: isMyProfile) ? StoryAlbumTabsView.height + 8 : 0),
            )
            return
        } else if let historyError {
            var configuration = UIButton.Configuration.plain()
            configuration.title = L10n.betterTG("Profile.TapToRetryFormat", historyError)
            let button = UIButton(configuration: configuration)
            button.titleLabel?.numberOfLines = 0
            button.titleLabel?.textAlignment = .center
            button.addTarget(self, action: #selector(retrySharedMedia), for: .touchUpInside)
            button.accessibilityHint = L10n.betterTG("Accessibility.RetrySharedMediaHint")
            collectionView.backgroundView = button
        } else {
            let label = UILabel()
            label.text = isLoading || availableSharedTabs == nil
                ? L10n.betterTG("Profile.Loading")
                : currentSharedTab.emptyText
            label.textAlignment = .center
            label.textColor = .secondaryLabel
            collectionView.backgroundView = label
        }
        // Over Posts with albums, or Gifts with collections, the text keeps below the folder tab, which sits where it
        // would be centred.
        let showsGiftTabs = currentSharedTab == .gifts && giftsPane?.showsCollectionTabs(canManage: isMyProfile) == true
        if showsAlbumTabs || showsGiftTabs, let content = collectionView.backgroundView {
            // The collection takes its old background off its superview when replaced, so it lets go first.
            collectionView.backgroundView = nil
            collectionView.backgroundView = TopInsetBackgroundView(
                content: content,
                topInset: StoryAlbumTabsView.height * 2,
            )
        }
    }

    private func initialStatus() -> String {
        displayedStatusText
    }

    /// PeerInfoHeaderNode's title with the emoji status and credibility icon after it; a topic's profile is titled by
    /// the topic.
    private func applyProfileTitle() {
        let badge = topic == nil ? PeerCredibilityBadge(chat: customChat) : nil
        let status = topic == nil ? PeerEmojiStatus(chat: customChat, badge: badge) : nil
        titleLabel.text = profileTitle()
        titleLabel.accessibilityLabel = badge.map { "\(profileTitle()), \($0.accessibilityLabel)" }
        titleStatusView.configure(status, client: client)
        titleStatusView.isHidden = status == nil
        titleBadgeView.image = badge?.image(font: titleLabel.font)
        titleBadgeView.isHidden = badge == nil
    }

    private func profileTitle() -> String {
        isSavedMessagesProfile ? L10n.telegram("Conversation.SavedMessages") : currentChatTitle
    }

    /// Telegram (avatarGalleryFallbackItem) opens the current photo at once and reconciles the list when it arrives.
    @objc private func avatarPressed() {
        if openStories() { return }
        guard avatarGalleryIsAvailable,
              activeAvatarGallery == nil,
              contextIsCurrent,
              presentedViewController == nil,
              let fallback = avatarGalleryFallbackItem
        else { return }
        avatarHistoryTask?.cancel()
        avatarReconciliationTask?.cancel()
        avatarHistoryTask = nil
        avatarHistoryRequestID = nil
        avatarReconciliationTask = nil
        avatarReconciliationRequestID = nil
        adoptAvatarHistory(nil)
        avatarHistoryKnownPhotoIDs = [fallback.id]
        avatarGalleryListLoaded = false
        let gallery = ProfileAvatarGalleryViewController(
            accountID: accountID,
            client: client,
            items: [fallback],
            selection: fallback.id,
            totalCount: 1,
            transitionSource: avatarTransitionTarget(item: fallback),
            transitionSourceProvider: { [weak self] item in
                self?.avatarTransitionTarget(item: item)
            },
        )
        gallery.contextIsCurrent = { [weak self] in
            // A same-account client renewal keeps the gallery: it moves its photos to the renewed client, and this
            // profile is replaced once the gallery closes.
            guard let self else { return false }
            return TDLib.shared.activeAccountID == accountID && !clientOwnerRetired && !restorationIdentity.revoked
        }
        // Telegram hides Share and Save for protected content and lets the account manage its own photos.
        gallery.allowsSaving = !customChat.chat.hasProtectedContent
        gallery.managesOwnPhotos = isSelfProfile
        gallery.onPhotosChanged = { [weak self] in
            self?.resetAvatarGalleryForMetadataChange()
        }
        gallery.onClientRenewed = { [weak self] in
            guard let self else { return }
            // A page or the list requested through the previous client is dropped; ask the renewed one.
            avatarHistoryTask?.cancel()
            avatarHistoryTask = nil
            avatarHistoryRequestID = nil
            if !avatarGalleryListLoaded || avatarReconciliationTask != nil {
                reconcileActiveAvatarGallery()
            }
        }
        gallery.onDismissed = { [weak self, weak gallery] in
            guard let self, let gallery, activeAvatarGallery === gallery else { return }
            activeAvatarGallery = nil
            avatarHistoryTask?.cancel()
            avatarReconciliationTask?.cancel()
            avatarHistoryTask = nil
            avatarHistoryRequestID = nil
            avatarReconciliationTask = nil
            avatarReconciliationRequestID = nil
            // A client renewed while the gallery covered this profile replaces the profile now.
            DispatchQueue.main.async { [weak self] in
                guard let self, !contextIsCurrent else { return }
                handleAccountChange()
            }
        }
        activeAvatarGallery = gallery
        present(gallery, animated: true)
        reconcileActiveAvatarGallery()
    }

    private func loadAvatarGalleryPayload(client: TDLibClient) async throws -> AvatarGalleryPayload {
        try await prepareAvatarGalleryClient(client)
        switch customChat.type {
        case .bot(let user),
             .user(let user):
            let info = try await client.getUserFullInfo(userId: user.id)
            let result = try await client.getUserProfilePhotos(limit: 100, offset: 0, userId: user.id)
            let historyItems = result.photos.map(ProfileAvatarGalleryItem.init(photo:))
            let publicItem = info.publicPhoto.map(ProfileAvatarGalleryItem.init(photo:))
            let rolePhotos = isSelfProfile
                ? [info.photo, info.publicPhoto].compactMap(\.self)
                : [info.personalPhoto, info.photo, info.publicPhoto].compactMap(\.self)
            let fullItemsByID = Dictionary(
                (rolePhotos.map(ProfileAvatarGalleryItem.init(photo:)) + historyItems)
                    .map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first },
            )
            var items = [ProfileAvatarGalleryItem]()
            var knownIDs = Set<Int64>()
            let appendItem: (ProfileAvatarGalleryItem?) -> Void = { item in
                guard let item, knownIDs.insert(item.id).inserted else { return }
                items.append(item)
            }
            let effectiveID = currentUserProfilePhoto?.id
            if let effectiveID, effectiveID != 0 {
                appendItem(fullItemsByID[effectiveID] ??
                    ProfileAvatarGalleryItem(profilePhoto: currentUserProfilePhoto))
            }
            if isSelfProfile {
                appendItem(info.photo.map(ProfileAvatarGalleryItem.init(photo:)))
            } else {
                appendItem((info.personalPhoto ?? info.photo ?? info.publicPhoto)
                    .map(ProfileAvatarGalleryItem.init(photo:)))
                if info.personalPhoto != nil {
                    appendItem(info.photo.map(ProfileAvatarGalleryItem.init(photo:)))
                }
            }
            for item in historyItems where item.id != publicItem?.id {
                appendItem(item)
            }
            let publicWasAlreadyCurrent = publicItem.map { knownIDs.contains($0.id) } == true
            if !publicWasAlreadyCurrent {
                appendItem(publicItem)
            }
            if items.isEmpty, !isSelfProfile,
               let fallback = ProfileAvatarGalleryItem(current: currentChatPhotoInfo)
            {
                items = [fallback]
                knownIDs = [fallback.id]
            }
            let resultIDs = Set(result.photos.map(\.id))
            let extraPhotoCount = knownIDs.count(where: { !resultIDs.contains($0) })
            let trailingPhotoID = !publicWasAlreadyCurrent && items.last?.id == publicItem?.id
                ? publicItem?.id
                : nil
            return AvatarGalleryPayload(
                extraPhotoCount: extraPhotoCount,
                historyRawOffset: result.photos.count,
                historyTotalCount: result.totalCount,
                items: items,
                totalCount: max(items.count, result.totalCount + extraPhotoCount),
                trailingPhotoID: trailingPhotoID,
                userID: user.id,
            )
        case .group(let group):
            let info = try await client.getBasicGroupFullInfo(basicGroupId: group.id)
            return try await chatPhotoPayload(current: info.photo ?? currentProfilePhoto, client: client)
        case .supergroup(let group):
            let info = try await client.getSupergroupFullInfo(supergroupId: group.id)
            return try await chatPhotoPayload(current: info.photo ?? currentProfilePhoto, client: client)
        }
    }

    /// Telegram (RequestUserPhotos) lists a group's or channel's earlier photos from its chat photo messages, after
    /// the current photo.
    private func chatPhotoPayload(current: ChatPhoto?, client: TDLibClient) async throws -> AvatarGalleryPayload {
        let found = try await client.searchChatMessages(
            chatId: customChat.id,
            filter: .searchMessagesFilterChatPhoto,
            fromMessageId: 0,
            limit: 100,
            offset: 0,
            query: "",
            senderId: nil,
            topicId: nil,
        )
        let history = Self.chatPhotoItems(found.messages)
        var items = [ProfileAvatarGalleryItem]()
        if let current {
            items.append(ProfileAvatarGalleryItem(photo: current))
        } else if let fallback = avatarGalleryFallbackItem {
            items.append(fallback)
        }
        var knownIDs = Set(items.map(\.id))
        for item in history where knownIDs.insert(item.id).inserted {
            items.append(item)
        }
        let historyIDs = Set(history.map(\.id))
        let extraPhotoCount = items.count(where: { !historyIDs.contains($0.id) })
        return AvatarGalleryPayload(
            extraPhotoCount: extraPhotoCount,
            historyRawOffset: 0,
            historyTotalCount: found.totalCount,
            items: items,
            totalCount: found.nextFromMessageId == 0
                ? items.count
                : max(items.count, found.totalCount + extraPhotoCount),
            trailingPhotoID: nil,
            userID: nil,
            chatID: customChat.id,
            nextMessageID: found.nextFromMessageId,
        )
    }

    private func loadMoreAvatarHistory() {
        guard avatarHistoryTask == nil,
              avatarReconciliationTask == nil,
              let client = avatarGalleryClient
        else { return }
        if let userID = avatarHistoryUserID {
            loadMoreUserPhotos(userID: userID, client: client)
        } else if let chatID = avatarHistoryChatID, avatarHistoryNextMessageID != 0 {
            loadMoreChatPhotos(chatID: chatID, client: client)
        }
    }

    /// A renewed client knows the chat's photos only once it has loaded the chat.
    private func prepareAvatarGalleryClient(_ client: TDLibClient) async throws {
        guard client.id != self.client.id else { return }
        _ = try await client.getChat(chatId: customChat.id)
    }

    private func loadMoreUserPhotos(userID: Int64, client: TDLibClient) {
        guard avatarHistoryRawOffset < avatarHistoryTotalCount, let activeAvatarGallery else { return }
        let offset = avatarHistoryRawOffset
        let metadataGeneration = avatarMetadataGeneration
        let requestID = UUID()
        avatarHistoryRequestID = requestID
        avatarHistoryTask = Task { [weak self, weak activeAvatarGallery] in
            guard let self else { return }
            defer {
                if avatarHistoryRequestID == requestID {
                    avatarHistoryRequestID = nil
                    avatarHistoryTask = nil
                }
            }
            do {
                try await prepareAvatarGalleryClient(client)
                let result = try await client.getUserProfilePhotos(limit: 100, offset: offset, userId: userID)
                guard let activeAvatarGallery, !Task.isCancelled,
                      avatarGalleryClient?.id == client.id,
                      avatarMetadataGeneration == metadataGeneration,
                      avatarHistoryRequestID == requestID,
                      avatarHistoryRawOffset == offset,
                      self.activeAvatarGallery === activeAvatarGallery
                else { return }
                avatarHistoryRawOffset = offset + result.photos.count
                avatarHistoryTotalCount = result.totalCount
                if result.photos.isEmpty {
                    avatarHistoryRawOffset = result.totalCount
                }
                let newItems = result.photos.compactMap { photo -> ProfileAvatarGalleryItem? in
                    let item = ProfileAvatarGalleryItem(photo: photo)
                    return self.avatarHistoryKnownPhotoIDs.insert(item.id).inserted ? item : nil
                }
                activeAvatarGallery.appendItems(
                    newItems,
                    before: avatarHistoryTrailingPhotoID,
                    totalCount: result.totalCount + avatarHistoryExtraPhotoCount,
                )
            } catch {
                guard let activeAvatarGallery, !Task.isCancelled,
                      avatarMetadataGeneration == metadataGeneration,
                      avatarHistoryRequestID == requestID,
                      self.activeAvatarGallery === activeAvatarGallery
                else { return }
                activeAvatarGallery.showMoreItemsRetry()
            }
        }
    }

    private func loadMoreChatPhotos(chatID: Int64, client: TDLibClient) {
        guard let activeAvatarGallery else { return }
        let fromMessageID = avatarHistoryNextMessageID
        let metadataGeneration = avatarMetadataGeneration
        let requestID = UUID()
        avatarHistoryRequestID = requestID
        avatarHistoryTask = Task { [weak self, weak activeAvatarGallery] in
            guard let self else { return }
            defer {
                if avatarHistoryRequestID == requestID {
                    avatarHistoryRequestID = nil
                    avatarHistoryTask = nil
                }
            }
            do {
                try await prepareAvatarGalleryClient(client)
                let found = try await client.searchChatMessages(
                    chatId: chatID,
                    filter: .searchMessagesFilterChatPhoto,
                    fromMessageId: fromMessageID,
                    limit: 100,
                    offset: 0,
                    query: "",
                    senderId: nil,
                    topicId: nil,
                )
                guard let activeAvatarGallery,
                      !Task.isCancelled,
                      avatarGalleryClient?.id == client.id,
                      avatarMetadataGeneration == metadataGeneration,
                      avatarHistoryRequestID == requestID,
                      avatarHistoryNextMessageID == fromMessageID,
                      self.activeAvatarGallery === activeAvatarGallery
                else { return }
                avatarHistoryNextMessageID = found.nextFromMessageId
                let newItems = Self.chatPhotoItems(found.messages).filter {
                    self.avatarHistoryKnownPhotoIDs.insert($0.id).inserted
                }
                // The last page fixes the count at what the gallery holds.
                activeAvatarGallery.appendItems(
                    newItems,
                    totalCount: found.nextFromMessageId == 0 ? 0 : found.totalCount + avatarHistoryExtraPhotoCount,
                )
            } catch {
                guard let activeAvatarGallery,
                      !Task.isCancelled,
                      avatarMetadataGeneration == metadataGeneration,
                      avatarHistoryRequestID == requestID,
                      self.activeAvatarGallery === activeAvatarGallery
                else { return }
                activeAvatarGallery.showMoreItemsRetry()
            }
        }
    }

    private func avatarTransitionTarget(item: ProfileAvatarGalleryItem) -> MediaGalleryTransitionTarget? {
        let itemContainsRenderedFile = item.photo.sizes.contains { $0.photo.id == renderedAvatarFileID }
        guard contextIsCurrent,
              renderedAvatarItemID == item.id,
              itemContainsRenderedFile,
              avatarView.window != nil
        else { return nil }
        return MediaGalleryTransitionTarget(
            messageID: item.id,
            sourceView: avatarView,
            validation: { [weak self, weak avatarView] in
                guard let self, let avatarView else { return false }
                return contextIsCurrent
                    && renderedAvatarItemID == item.id
                    && item.photo.sizes.contains { $0.photo.id == self.renderedAvatarFileID }
                    && self.avatarView === avatarView
                    && avatarView.window != nil
            },
        )
    }

    @objc private func tabChanged() {
        // Leaving Gifts ends its reordering, saving what moved.
        if isReorderingGifts, currentSharedTab != .gifts { setReorderingGifts(false) }
        updateRightBarItems()
        cancelSharedItemDownload(cancelInTDLib: true)
        sharedViewportGeneration &+= 1
        restoredViewport = nil
        historyRequest.invalidate()
        historyTask?.cancel()
        historyTask = nil
        sharedMessageRefresh?.stop()
        messagesByID = [:]
        sharedCellSignatures = [:]
        oldestMessageID = nil
        hasMore = true
        historyError = nil
        sharedTotalMessageCount = nil
        groupsInCommonGeneration &+= 1
        groupsInCommonTask?.cancel()
        groupsInCommonTask = nil
        groupsInCommon = []
        groupsByID = [:]
        groupsInCommonOffset = 0
        groupsInCommonHasMore = true
        if selectedPostIDs != nil { setPostSelection(nil) }
        if selectedMessageIDs != nil { setMessageSelection(nil) }
        if isReorderingPosts { setReorderingPosts(false) }
        selectedAlbumID = nil
        updateAlbumAddButton()
        postsGeneration &+= 1
        postsTask?.cancel()
        postsTask = nil
        posts = []
        postsByID = [:]
        postsHasMore = true
        similarGeneration &+= 1
        similarTask?.cancel()
        similarTask = nil
        similarChats = []
        similarByID = [:]
        similarLoaded = false
        configureSharedMessageRefresh()
        collectionView.collectionViewLayout.invalidateLayout()
        // An empty snapshot comes first: chat IDs and message IDs never share a cell across panes.
        applySnapshot(animated: false)
        loadMore()
    }

    /// The pane shows once TDLib reports a story saved to the profile.
    private func loadPostsCount() {
        guard listsPosts, postsCountTask == nil, postsCount == nil, contextIsCurrent else { return }
        let client = client
        let chatID = customChat.id
        let readsArchive = isMyProfile
        postsCountTask = Task { [weak self] in
            let page = try? await client.send(TDNativeRequests.getChatPostedToChatPageStories(
                chatId: chatID, fromStoryId: 0, limit: 1,
            ))
            let albums = try? await client.send(TDNativeRequests.getChatStoryAlbums(chatId: chatID))
            let archive = readsArchive
                ? try? await client.send(TDNativeRequests.getChatArchivedStories(
                    chatId: chatID,
                    fromStoryId: 0,
                    limit: 1,
                ))
                : nil
            guard let self, !Task.isCancelled, contextIsCurrent else { return }
            postsCountTask = nil
            postsCount = page?.totalCount ?? 0
            storyAlbums = albums?.albums.map { (id: $0.id, name: $0.name) } ?? []
            #if DEBUG
                // `-ui-probe-story-albums` names two made-up albums so the folder tab shows on any profile; a
                // made-up album shows the first six posts, and changing it fails in TDLib.
                if storyAlbums.isEmpty, ProcessInfo.processInfo.arguments.contains("-ui-probe-story-albums") {
                    storyAlbums = [(id: 9_000_001, name: "Travel"), (id: 9_000_002, name: "Cats")]
                }
            #endif
            if readsArchive { archivedPostsCount = archive?.totalCount ?? 0 }
            updateSharedTabAvailability()
        }
    }

    private func loadMorePosts() {
        guard restoredViewport == nil, postsTask == nil, postsHasMore, contextIsCurrent else { return }
        let client = client
        let chatID = customChat.id
        let fromStoryID = posts.last.map(Int.init) ?? 0
        let generation = postsGeneration
        let isArchive = currentSharedTab == .archivedPosts
        let albumID = isArchive ? nil : selectedAlbumID
        let offset = posts.count
        historyError = nil
        postsTask = Task { [weak self] in
            do {
                // A made-up album of `-ui-probe-story-albums` shows the first six posts; release builds have none.
                let probeAlbum = Self.isProbeStoryAlbum(albumID)
                let page: TDNativeStories =
                    if probeAlbum {
                        offset > 0
                            ? TDNativeStories(totalCount: 6, stories: [], pinnedStoryIds: [])
                            : try await client.send(TDNativeRequests.getChatPostedToChatPageStories(
                                chatId: chatID, fromStoryId: 0, limit: 6,
                            ))
                    } else if let albumID {
                        try await client.send(TDNativeRequests.getStoryAlbumStories(
                            chatId: chatID, storyAlbumId: albumID, offset: offset, limit: 30,
                        ))
                    } else if isArchive {
                        try await client.send(TDNativeRequests.getChatArchivedStories(
                            chatId: chatID, fromStoryId: fromStoryID, limit: 30,
                        ))
                    } else {
                        try await client.send(TDNativeRequests.getChatPostedToChatPageStories(
                            chatId: chatID, fromStoryId: fromStoryID, limit: 30,
                        ))
                    }
                guard let self, postsGeneration == generation, contextIsCurrent else { return }
                postsTask = nil
                if albumID == nil { pinnedPostIDs.formUnion(page.pinnedStoryIds) }
                var added = 0
                for story in page.stories where postsByID[Int64(story.id)] == nil {
                    postsByID[Int64(story.id)] = story
                    posts.append(Int64(story.id))
                    added += 1
                }
                if isArchive {
                    archivedPostsCount = page.totalCount
                } else if albumID == nil {
                    postsCount = page.totalCount
                }
                postsHasMore = added > 0 && posts.count < page.totalCount
                applySnapshot()
            } catch {
                guard let self, postsGeneration == generation else { return }
                postsTask = nil
                historyError = SharedTab.posts.loadFailedText
                applySnapshot()
            }
        }
        if posts.isEmpty { applySnapshot() }
    }

    /// PeerInfoStoryPaneNode.openContextMenu: for a story the account may manage Archive or Unarchive, Pin or Unpin on
    /// Posts (three at most) and Delete after a confirmation, and Forward for any public story that may be forwarded.
    /// Telegram's albums, Edit, Reorder and Select are left out.
    private func postMenuActions(_ story: Story) -> [TelegramContextMenuAction] {
        var actions = [TelegramContextMenuAction]()
        let isArchive = currentSharedTab == .archivedPosts
        if story.canToggleIsPostedToChatPage {
            actions.append(TelegramContextMenuAction(
                title: L10n.telegram(isArchive ? "StoryList.ItemAction.Unarchive" : "StoryList.ItemAction.Archive"),
                image: UIImage(systemName: isArchive ? "tray.and.arrow.up" : "archivebox"),
            ) { [weak self] in self?.setPostArchived(story, archived: !isArchive) })
            if !isArchive {
                let isPinned = pinnedPostIDs.contains(story.id)
                actions.append(TelegramContextMenuAction(
                    title: L10n.telegram(isPinned ? "StoryList.ItemAction.Unpin" : "StoryList.ItemAction.Pin"),
                    image: UIImage(systemName: isPinned ? "pin.slash" : "pin"),
                ) { [weak self] in self?.setPostPinned(story, pinned: !isPinned) })
            }
        }
        // Forward for a public story that may be forwarded.
        if story.canBeForwarded, StoryMoreMenu.isPublic(story) {
            actions.append(TelegramContextMenuAction(
                title: L10n.telegram("StoryList.ItemAction.Forward"),
                image: UIImage(systemName: "arrowshape.turn.up.right"),
            ) { [weak self] in self?.forwardPost(story) })
        }
        if story.canBeDeleted {
            actions.append(TelegramContextMenuAction(
                title: L10n.telegram("StoryList.ItemAction.Delete"),
                image: UIImage(systemName: "trash"),
                isDestructive: true,
            ) { [weak self] in self?.confirmDeletePost(story) })
        }
        if managesStories, currentSharedTab == .posts {
            // PeerInfoStoryPaneNode puts Add to Album first and Remove from Album with the rest.
            actions.insert(addToAlbumAction(story), at: 0)
            if let albumID = selectedAlbumID {
                actions.append(TelegramContextMenuAction(
                    title: L10n.telegram("Stories.MenuRemoveFromAlbum"),
                    image: UIImage(systemName: "folder.badge.minus"),
                ) { [weak self] in self?.removePostFromAlbum(story.id, albumID: albumID) })
            }
        }
        if canReorderPost(story) {
            actions.append(TelegramContextMenuAction(
                title: L10n.telegram("BotPreviews.MenuReorder"),
                image: UIImage(systemName: "arrow.up.arrow.down"),
            ) { [weak self] in self?.setReorderingPosts(true) })
        }
        if story.canToggleIsPostedToChatPage || story.canBeDeleted {
            var select = TelegramContextMenuAction(
                title: L10n.telegram("Conversation.ContextMenuSelect"),
                image: UIImage(systemName: "checkmark.circle"),
            ) { [weak self] in self?.setPostSelection([Int64(story.id)]) }
            select.startsNewSection = true
            actions.append(select)
        }
        return actions
    }

    /// updateStoriesArePinned: Archive takes the story off the profile; Unarchive puts it back.
    private func setPostArchived(_ story: Story, archived: Bool) {
        let client = client
        let chatID = customChat.id
        Task { [weak self] in
            do {
                _ = try await client.send(TDNativeRequests.toggleStoryIsPostedToChatPage(
                    storyPosterChatId: chatID, storyId: story.id, isPostedToChatPage: !archived,
                ))
                guard let self, contextIsCurrent else { return }
                if archived, currentSharedTab == .posts { removePost(story.id) }
                postsCount = nil
                showInfoToast(L10n.telegramPlural(
                    archived ? "StoryList.ToastArchived.Text" : "StoryList.ToastUnarchived.Text",
                    count: 1,
                ))
            } catch {
                self?.presentChatListActionFailure()
            }
        }
    }

    /// updatePinnedToTopStories: at most three, pinned ones first.
    private func setPostPinned(_ story: Story, pinned: Bool) {
        var ids = posts.map(Int.init).filter { pinnedPostIDs.contains($0) }
        if pinned {
            guard ids.count < 3 else {
                showInfoToast(L10n.telegramPlural("StoryList.ToastPinLimit.Text", count: 3))
                return
            }
            ids.insert(story.id, at: 0)
        } else {
            ids.removeAll { $0 == story.id }
        }
        let client = client
        let chatID = customChat.id
        Task { [weak self] in
            do {
                _ = try await client.send(TDNativeRequests.setChatPinnedStories(chatId: chatID, storyIds: ids))
                guard let self, contextIsCurrent, currentSharedTab == .posts else { return }
                pinnedPostIDs = Set(ids)
                let pinnedOrder = ids.map(Int64.init)
                posts = pinnedOrder + posts.filter { !pinnedOrder.contains($0) }
                    .sorted { lhs, rhs in lhs > rhs }
                applySnapshot()
                showInfoToast(pinned
                    ? L10n.telegramPlural("StoryList.ToastPinned.Title", count: 1)
                        + ". " + L10n.telegramPlural("StoryList.ToastPinned.Text", count: 1)
                    : L10n.telegramPlural("StoryList.ToastUnpinned.Text", count: 1))
            } catch {
                self?.presentChatListActionFailure()
            }
        }
    }

    /// presentDeleteConfirmation: an action sheet, then deleteStories.
    private func confirmDeletePost(_ story: Story) {
        let sheet = UIAlertController(
            title: L10n.telegramPlural("StoryList.DeleteConfirmation.Title", count: 1),
            message: nil,
            preferredStyle: .actionSheet,
        )
        sheet
            .addAction(UIAlertAction(title: L10n.telegram("StoryList.DeleteConfirmation.Action"), style: .destructive) {
                [weak self] _ in
                guard let self else { return }
                let client = client
                let chatID = customChat.id
                Task { [weak self] in
                    do {
                        _ = try await client.send(TDNativeRequests.deleteStory(
                            storyPosterChatId: chatID,
                            storyId: story.id,
                        ))
                        guard let self, contextIsCurrent else { return }
                        removePost(story.id)
                    } catch {
                        self?.presentChatListActionFailure()
                    }
                }
            })
        sheet.addAction(UIAlertAction(title: L10n.telegram("Common.Cancel"), style: .cancel))
        anchorPopover(of: sheet)
        present(sheet, animated: true)
    }

    private func forwardPost(_ story: Story) {
        let client = client
        guard let picker = StoryForwarding.picker(client: client, onChosen: { [weak self] chat, topic in
            StoryForwarding.send(
                storyChatID: story.posterChatId,
                storyID: story.id,
                to: chat.chat,
                topic: topic,
                client: client,
            ) { [weak self] result in
                switch result {
                case .success(let tooltip): self?.showInfoToast(tooltip)
                case .failure: self?.presentChatListActionFailure()
                }
            }
        }) else { return }
        present(picker, animated: true)
    }

    /// PeerInfoStoryPaneNode's selection: Cancel in the bar, a check on each tile and BottomActionsPanelComponent's
    /// Pin or Unpin (on Posts), Archive or Unarchive and Delete in the bottom bar. Nil ends it.
    private func setPostSelection(_ ids: Set<Int64>?) {
        selectedPostIDs = ids
        if ids != nil, postSelectionToolbar == nil {
            let isArchive = currentSharedTab == .archivedPosts
            let toolbar = StickerSelectionToolbar(titles: [
                isArchive ? "" : L10n.telegram("StoryList.ActionPanel.Pin"),
                L10n.telegram(isArchive ? "StoryList.ActionPanel.Unarchive" : "StoryList.ActionPanel.Archive"),
                L10n.telegram("StoryList.ActionPanel.Delete"),
            ])
            toolbar.deleteButton.addAction(UIAction { [weak self] _ in self?.pinSelectedPosts() }, for: .touchUpInside)
            toolbar.archiveButton.addAction(UIAction { [weak self] _ in
                self?.archiveSelectedPosts(archived: !isArchive)
            }, for: .touchUpInside)
            toolbar.shareButton.addAction(
                UIAction { [weak self] _ in self?.deleteSelectedPosts() },
                for: .touchUpInside,
            )
            toolbar.shareButton.setTitleColor(.systemRed, for: .normal)
            toolbar.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(toolbar)
            NSLayoutConstraint.activate([
                toolbar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                toolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                toolbar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                toolbar.topAnchor.constraint(
                    equalTo: view.safeAreaLayoutGuide.bottomAnchor,
                    constant: -StickerSelectionToolbar.contentHeight,
                ),
            ])
            postSelectionToolbar = toolbar
            additionalSafeAreaInsets.bottom += StickerSelectionToolbar.contentHeight
            navigationItem.rightBarButtonItem = UIBarButtonItem(
                title: L10n.telegram("Common.Cancel"),
                primaryAction: UIAction { [weak self] _ in self?.setPostSelection(nil) },
            )
        } else if ids == nil, let toolbar = postSelectionToolbar {
            postSelectionToolbar = nil
            additionalSafeAreaInsets.bottom -= StickerSelectionToolbar.contentHeight
            toolbar.removeFromSuperview()
            updateActionAvailability()
        }
        updatePostSelection()
    }

    private func updatePostSelection() {
        updateAlbumAddButton()
        let selected = selectedPostIDs ?? []
        postSelectionToolbar?.update(hasSelection: !selected.isEmpty)
        if currentSharedTab == .posts {
            // Unpin when every selected story is pinned, as Telegram's panel offers.
            let allPinned = !selected.isEmpty && selected.allSatisfy { pinnedPostIDs.contains(Int($0)) }
            postSelectionToolbar?.deleteButton.setTitle(
                L10n.telegram(allPinned ? "StoryList.ActionPanel.Unpin" : "StoryList.ActionPanel.Pin"),
                for: .normal,
            )
        }
        var snapshot = dataSource.snapshot()
        snapshot.reconfigureItems(snapshot.itemIdentifiers)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func pinSelectedPosts() {
        guard let selected = selectedPostIDs, !selected.isEmpty else { return }
        let ids = selected.map(Int.init)
        let unpins = ids.allSatisfy(pinnedPostIDs.contains)
        var pinned = posts.map(Int.init).filter { pinnedPostIDs.contains($0) }
        if unpins {
            pinned.removeAll(where: ids.contains)
        } else {
            let added = ids.filter { !pinnedPostIDs.contains($0) }
            guard pinned.count + added.count <= 3 else {
                showInfoToast(L10n.telegramPlural("StoryList.ToastPinLimit.Text", count: 3))
                return
            }
            pinned = added + pinned
        }
        let client = client
        let chatID = customChat.id
        let count = ids.count
        Task { [weak self] in
            do {
                _ = try await client.send(TDNativeRequests.setChatPinnedStories(chatId: chatID, storyIds: pinned))
                guard let self, contextIsCurrent else { return }
                pinnedPostIDs = Set(pinned)
                let order = pinned.map(Int64.init)
                posts = order + posts.filter { !order.contains($0) }.sorted(by: >)
                setPostSelection(nil)
                applySnapshot()
                showInfoToast(unpins
                    ? L10n.telegramPlural("StoryList.ToastUnpinned.Text", count: count)
                    : L10n.telegramPlural("StoryList.ToastPinned.Title", count: count))
            } catch {
                self?.presentChatListActionFailure()
            }
        }
    }

    private func archiveSelectedPosts(archived: Bool) {
        guard let selected = selectedPostIDs, !selected.isEmpty else { return }
        let client = client
        let chatID = customChat.id
        let ids = selected.map(Int.init)
        Task { [weak self] in
            for id in ids {
                _ = try? await client.send(TDNativeRequests.toggleStoryIsPostedToChatPage(
                    storyPosterChatId: chatID, storyId: id, isPostedToChatPage: !archived,
                ))
            }
            guard let self, contextIsCurrent else { return }
            if archived, currentSharedTab == .posts { ids.forEach(removePost) }
            postsCount = nil
            setPostSelection(nil)
            showInfoToast(L10n.telegramPlural(
                archived ? "StoryList.ToastArchived.Text" : "StoryList.ToastUnarchived.Text",
                count: ids.count,
            ))
        }
    }

    private func deleteSelectedPosts() {
        guard let selected = selectedPostIDs, !selected.isEmpty else { return }
        let ids = selected.map(Int.init)
        let sheet = UIAlertController(
            title: L10n.telegramPlural("StoryList.DeleteConfirmation.Title", count: ids.count),
            message: nil,
            preferredStyle: .actionSheet,
        )
        sheet
            .addAction(UIAlertAction(title: L10n.telegram("StoryList.DeleteConfirmation.Action"), style: .destructive) {
                [weak self] _ in
                guard let self else { return }
                let client = client
                let chatID = customChat.id
                Task { [weak self] in
                    for id in ids {
                        _ = try? await client.send(TDNativeRequests.deleteStory(storyPosterChatId: chatID, storyId: id))
                    }
                    guard let self, contextIsCurrent else { return }
                    ids.forEach(removePost)
                    setPostSelection(nil)
                }
            })
        sheet.addAction(UIAlertAction(title: L10n.telegram("Common.Cancel"), style: .cancel))
        anchorPopover(of: sheet)
        present(sheet, animated: true)
    }

    private func removePost(_ storyID: Int) {
        let id = Int64(storyID)
        posts.removeAll { $0 == id }
        postsByID[id] = nil
        pinnedPostIDs.remove(storyID)
        applySnapshot()
    }

    /// canReorder: an album with two stories or more, or in All Stories a pinned story among two pinned or more.
    private func canReorderPost(_ story: Story) -> Bool {
        guard managesStories, currentSharedTab == .posts else { return false }
        if selectedAlbumID != nil { return posts.count > 1 }
        return pinnedPostIDs.contains(story.id) && pinnedPostIDs.count > 1
    }

    /// The items a finger may move: all of an album's, or the pinned ones at the top of All Stories.
    private func reorderableRange() -> Range<Int> {
        if selectedAlbumID != nil { return 0..<posts.count }
        return 0..<posts.prefix { pinnedPostIDs.contains(Int($0)) }.count
    }

    /// beginReordering and endReordering: Done in the bar while it lasts; ending saves the new order,
    /// reorderStoryAlbumStories in an album and setChatPinnedStories for the pinned ones.
    private func setReorderingPosts(_ reordering: Bool) {
        guard reordering != isReorderingPosts else { return }
        isReorderingPosts = reordering
        reorderGesture.isEnabled = reordering
        updateAlbumAddButton()
        configureAlbumTabs(albumTabsView)
        if reordering {
            navigationItem.rightBarButtonItem = UIBarButtonItem.telegramDone(
                target: self,
                action: #selector(finishReorderingPosts),
            )
            return
        }
        updateActionAvailability()
        if albumOrderChanged {
            albumOrderChanged = false
            let client = client
            let chatID = customChat.id
            let albumIDs = storyAlbums.map(\.id)
            Task { [weak self] in
                do {
                    _ = try await client.send(TDNativeRequests.reorderStoryAlbums(
                        chatId: chatID,
                        storyAlbumIds: albumIDs,
                    ))
                } catch {
                    self?.presentChatListActionFailure()
                }
            }
        }
        guard postOrderChanged else { return }
        postOrderChanged = false
        let ids = posts.map(Int.init)
        let client = client
        let chatID = customChat.id
        let albumID = selectedAlbumID
        let pinned = Array(ids.prefix(reorderableRange().count))
        Task { [weak self] in
            do {
                try await Self.saveStoryOrder(
                    client: client, chatID: chatID, albumID: albumID, ids: ids, pinned: pinned,
                )
            } catch {
                self?.presentChatListActionFailure()
            }
        }
    }

    @objc private func finishReorderingPosts() {
        setReorderingPosts(false)
    }

    /// GiftsListView.beginReordering / endReordering: Done in the bar while it lasts; ending saves what moved.
    private func setReorderingGifts(_ reordering: Bool) {
        guard reordering != isReorderingGifts, let giftsPane else { return }
        isReorderingGifts = reordering
        reorderGesture.isEnabled = reordering
        for view in collectionView.visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionHeader) {
            configureGiftCollectionTabs(view as? StoryAlbumTabsView)
        }
        if reordering {
            navigationItem.rightBarButtonItems = [UIBarButtonItem.telegramDone(
                target: self,
                action: #selector(finishReorderingGifts),
            )]
            return
        }
        let giftsMoved = giftOrderChanged
        let collectionsMoved = giftCollectionOrderChanged
        giftOrderChanged = false
        giftCollectionOrderChanged = false
        updateActionAvailability()
        guard giftsMoved || collectionsMoved else { return }
        giftsPane.commitOrder(giftsMoved: giftsMoved, collectionsMoved: collectionsMoved, host: self)
    }

    @objc private func finishReorderingGifts() {
        setReorderingGifts(false)
    }

    private func giftsReorderAction() -> TelegramContextMenuAction {
        TelegramContextMenuAction(
            title: L10n.telegram("PeerInfo.Gifts.Reorder"),
            image: UIImage(systemName: "arrow.up.arrow.down"),
        ) { [weak self] in self?.setReorderingGifts(true) }
    }

    /// SparseItemGrid's reordering: the held tile follows the finger within the movable range.
    @objc private func reorderPanned(_ gesture: UILongPressGestureRecognizer) {
        let point = gesture.location(in: collectionView)
        switch gesture.state {
        case .began:
            let range = isReorderingGifts ? 0..<(giftsPane?.reorderableCount ?? 0) : reorderableRange()
            guard let path = collectionView.indexPathForItem(at: point), range.contains(path.item) else { return }
            collectionView.beginInteractiveMovementForItem(at: path)
        case .changed:
            collectionView.updateInteractiveMovementTargetPosition(point)
        case .ended:
            collectionView.endInteractiveMovement()
        default:
            collectionView.cancelInteractiveMovement()
        }
    }

    /// The shown album again, after stories join it.
    private func reloadAlbum() {
        let id = selectedAlbumID
        selectedAlbumID = nil
        selectAlbum(id)
    }

    /// Add Stories stands at the bottom of an album the account manages while the grid doesn't select.
    private func updateAlbumAddButton() {
        let shows = currentSharedTab == .posts && selectedAlbumID != nil && managesStories && selectedPostIDs == nil
            && !isReorderingPosts
        if shows, albumAddButton == nil {
            var configuration = UIButton.Configuration.prominentGlass()
            configuration.title = L10n.telegram("Stories.AddStoriesEmpty")
            configuration.image = UIImage(systemName: "plus")
            configuration.imagePadding = 6
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = .systemFont(ofSize: 17, weight: .semibold)
                return outgoing
            }
            let button = UIButton(configuration: configuration)
            button.addAction(UIAction { [weak self] _ in self?.presentAddStoriesToAlbum() }, for: .touchUpInside)
            button.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(button)
            NSLayoutConstraint.activate([
                button.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 28),
                button.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -28),
                button.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
                button.heightAnchor.constraint(equalToConstant: 52),
            ])
            albumAddButton = button
        } else if !shows, let button = albumAddButton {
            albumAddButton = nil
            button.removeFromSuperview()
        }
    }

    /// presentAddStoriesToFolder: the account's stories not in the album yet, added in the grid's order.
    private func presentAddStoriesToAlbum() {
        guard let albumID = selectedAlbumID, contextIsCurrent else { return }
        let picker = StorySelectionViewController(
            chatID: customChat.id,
            excluding: posts.map(Int.init),
            client: client,
        )
        picker.onAdd = { [weak self] ids in self?.addPosts(ids, toAlbum: albumID) }
        present(TelegramNavigationController(rootViewController: picker), animated: true)
    }

    private func selectAlbum(_ id: Int?) {
        guard id != selectedAlbumID, selectedPostIDs == nil, !isReorderingPosts else { return }
        selectedAlbumID = id
        updateAlbumAddButton()
        postsGeneration &+= 1
        postsTask?.cancel()
        postsTask = nil
        posts = []
        postsByID = [:]
        postsHasMore = true
        applySnapshot(animated: false)
        // The tabs redraw with the new choice.
        configureAlbumTabs(albumTabsView)
        loadMorePosts()
    }

    /// PeerInfoStoryPaneNode opens the story among the pane's stories (PeerStoryListContentContextImpl).
    private func openPost(_ storyID: Int, sourceView: UIView?) {
        StoryViewerController.present(
            .storyList(chatID: customChat.id, storyIDs: posts.map(Int.init), initialStoryID: storyID),
            client: client,
            from: self,
            sourceView: sourceView,
        ) { [weak self] in
            guard let self else { return }
            TelegramUndoToast.show(text: L10n.telegram("Story.TooltipExpired"), in: view, bottomInset: 12, undo: nil)
        }
    }

    /// PeerInfoData appends Similar Channels or Similar Bots once the recommendations are known.
    private func loadSimilarCount() {
        guard similarCountTask == nil, similarCount == nil, contextIsCurrent else { return }
        let client = client
        let chatID = customChat.id
        let botID = customChat.bot == nil ? nil : customChat.user?.id
        guard listsSimilarChannels || botID != nil else { return }
        similarCountTask = Task { [weak self] in
            let count: TDNativeCount? =
                if let botID {
                    try? await client.send(TDNativeRequests.getBotSimilarBotCount(botUserId: botID, returnLocal: false))
                } else {
                    try? await client.send(TDNativeRequests.getChatSimilarChatCount(chatId: chatID, returnLocal: false))
                }
            guard let self, !Task.isCancelled, contextIsCurrent else { return }
            similarCountTask = nil
            similarCount = count?.count ?? 0
            updateSharedTabAvailability()
        }
    }

    /// PeerInfoRecommendedPeersPane: getChatSimilarChats for a channel, getBotSimilarBots for a bot.
    private func loadSimilar() {
        guard restoredViewport == nil, similarTask == nil, !similarLoaded, contextIsCurrent else { return }
        let client = client
        let chatID = customChat.id
        let botID = customChat.bot == nil ? nil : customChat.user?.id
        let generation = similarGeneration
        historyError = nil
        similarTask = Task { [weak self] in
            do {
                var chatIDs = [Int64]()
                if let botID {
                    let bots = try await client.send(TDNativeRequests.getBotSimilarBots(botUserId: botID))
                    for userID in bots.userIds {
                        guard self?.readsSimilar(generation) == true else { return }
                        if let chat = try? await client.createPrivateChat(force: false, userId: userID) {
                            chatIDs.append(chat.id)
                        }
                    }
                } else {
                    chatIDs = try await client.send(TDNativeRequests.getChatSimilarChats(chatId: chatID)).chatIds
                }
                var loaded = [CustomChat]()
                for id in chatIDs {
                    guard self?.readsSimilar(generation) == true else { return }
                    if let chat = await RootVM.shared.getCustomChatForNavigation(from: id, client: client) {
                        loaded.append(chat)
                    }
                }
                guard let self, readsSimilar(generation) else { return }
                similarTask = nil
                similarLoaded = true
                for chat in loaded where similarByID[chat.id] == nil {
                    similarByID[chat.id] = chat
                    similarChats.append(chat.id)
                }
                applySnapshot()
            } catch {
                guard let self, readsSimilar(generation) else { return }
                similarTask = nil
                historyError = currentSharedTab.loadFailedText
                applySnapshot()
            }
        }
        if similarChats.isEmpty { applySnapshot() }
    }

    private func readsSimilar(_ generation: UInt64) -> Bool {
        !Task.isCancelled && similarGeneration == generation && contextIsCurrent && currentSharedTab.isSimilar
    }

    private func applySimilarSnapshot(animated: Bool, completion: (() -> Void)?) {
        var snapshot = NSDiffableDataSourceSnapshot<Section, Int64>()
        snapshot.appendSections([.messages])
        snapshot.appendItems(similarChats)
        dataSource.apply(snapshot, animatingDifferences: animated) { completion?() }
        updateEmptyBackground(isEmpty: similarChats.isEmpty, isLoading: similarTask != nil)
    }

    /// Telegram shows a pane only when it has content (`peerInfoAvailableMediaPanes`). TDLib's local counts answer at
    /// once; a count TDLib does not know locally comes from the server, and its pane shows meanwhile.
    private func loadSharedTabAvailability() {
        loadSimilarCount()
        loadPostsCount()
        sharedTabCountTask?.cancel()
        let client = client
        let chatID = customChat.id
        let topic = topic
        let filters = SharedTab.allCases.compactMap { tab in tab.filter.map { (tab, $0) } }
        sharedTabCountTask = Task { [weak self] in
            var counts = [SharedTab: Int]()
            var unknown = [(SharedTab, SearchMessagesFilter)]()
            for (tab, filter) in filters {
                guard !Task.isCancelled else { return }
                let local = try? await client.getChatMessageCount(
                    chatId: chatID, topicId: topic, filter: filter, returnLocal: true,
                )
                if let count = local?.count, count >= 0 {
                    counts[tab] = count
                } else {
                    unknown.append((tab, filter))
                }
            }
            guard self?.applySharedTabCounts(counts) == true else { return }
            for (tab, filter) in unknown {
                let remote = try? await client.getChatMessageCount(
                    chatId: chatID, topicId: topic, filter: filter, returnLocal: false,
                )
                guard let count = remote?.count, count >= 0 else { continue }
                guard self?.applySharedTabCounts([tab: count]) == true else { return }
            }
            if !Task.isCancelled { self?.sharedTabCountTask = nil }
        }
    }

    /// Records counts read by the current client; false once the read is stale.
    private func applySharedTabCounts(_ counts: [SharedTab: Int]) -> Bool {
        guard !Task.isCancelled, contextIsCurrent else { return false }
        sharedTabCounts.merge(counts) { _, new in new }
        sharedTabCountsLoaded = true
        updateSharedTabAvailability()
        return true
    }

    /// Shows the panes with content and keeps the selection on one of them. A user's Groups pane waits for the
    /// common group count from the full info.
    private func updateSharedTabAvailability() {
        guard sharedTabCountsLoaded else { return }
        let listsGroups = customChat.user != nil && !isSelfProfile
        if listsGroups, groupsInCommonCount == nil { return }
        // Posts come first, so the panes wait for TDLib's count of them.
        if listsPosts, postsCount == nil { return }
        if isMyProfile, archivedPostsCount == nil { return }
        if listsGifts, giftCount == nil { return }
        // A group's Members pane comes first, so the panes wait for the member count in its full info.
        if listsMembers, !membersInfoLoaded { return }
        // Saved Messages' Chats pane comes first, so its panes wait for the first page of sublists.
        if isSavedMessagesProfile, topic == nil {
            makeSavedChatsPaneIfNeeded()
            if savedChatsPane?.hasLoaded != true { return }
        }
        let showsMembers = showsMembersPane
        let showsSavedChats = showsSavedChats
        let tabs = SharedTab.allCases.filter { tab in
            switch tab {
            case .savedChats: showsSavedChats
            case .members: showsMembers
            case .groupsInCommon: listsGroups && (groupsInCommonCount ?? 0) > 0
            case .similarChannels: listsSimilarChannels && (similarCount ?? 0) > 0
            case .similarBots: customChat.bot != nil && (similarCount ?? 0) > 0
            // PeerInfoData always lists My Profile's posts and adds the archive once it has stories.
            case .posts: isMyProfile || (postsCount ?? 0) > 0
            case .archivedPosts: isMyProfile && (archivedPostsCount ?? 0) > 0
            case .gifts: listsGifts && (giftCount ?? 0) > 0
            case .audio,
                 .files,
                 .gifs,
                 .links,
                 .media,
                 .voice: sharedTabCounts[tab].map { $0 > 0 } ?? true
            }
        }
        if showsMembers { makeMembersPaneIfNeeded() }
        // PeerInfoData's short list: the members of a group of five or fewer read at once and stand under the info.
        if listsMembers, !showsMembers {
            makeMembersPaneIfNeeded()
            if membersPane?.rows.isEmpty == true { membersPane?.loadMore() }
        }
        updateShortMembers()
        if tabs.contains(.gifts) { makeGiftsPaneIfNeeded() }
        guard tabs != availableSharedTabs else { return }
        let wasResolved = availableSharedTabs != nil
        availableSharedTabs = tabs
        let previousTab = selectedSharedTab
        // Telegram opens on the first pane, Members for a large group.
        let firstTurnedUp = wasResolved && tabs.first == .savedChats && previousTab != .savedChats
            && !sharedTabChosenByUser && restoration == nil
        if !tabs.contains(selectedSharedTab) || !wasResolved && restoration == nil || firstTurnedUp,
           let first = tabs.first
        {
            selectedSharedTab = first
        }
        if let preferred = preferredSharedTab, tabs.contains(preferred), !sharedTabChosenByUser {
            selectedSharedTab = preferred
            preferredSharedTab = nil
            sharedTabChosenByUser = true
        }
        sharedTabs.configure(items: sharedTabItems(tabs), selectedID: tabs.isEmpty ? nil : selectedSharedTab.rawValue)
        sharedTabs.alpha = tabs.isEmpty ? 0 : 1
        sharedTabs.isUserInteractionEnabled = !tabs.isEmpty
        sharedTabsHeightConstraint.constant = tabs.isEmpty ? 0 : 58
        view.setNeedsLayout()
        if selectedSharedTab != previousTab || tabs.isEmpty {
            tabChanged()
        } else if !wasResolved {
            // The first counts start the selected pane, or refresh a restored one's empty text.
            if restoration == nil { loadMore() }
            applySnapshot(animated: false)
        }
    }

    /// Telegram's Groups pane (`PeerInfoGroupsInCommonPaneNode`): the groups shared with this user, a page at a time.
    private func loadMoreGroupsInCommon() {
        guard restoredViewport == nil, groupsInCommonTask == nil, groupsInCommonHasMore, contextIsCurrent,
              let userID = customChat.user?.id else { return }
        let client = client
        let offset = groupsInCommonOffset
        let generation = groupsInCommonGeneration
        historyError = nil
        groupsInCommonTask = Task { [weak self] in
            do {
                let page = try await client.getGroupsInCommon(userId: userID, offsetChatId: offset, limit: 50)
                var loaded = [CustomChat]()
                for chatID in page.chatIds {
                    guard self?.readsGroupsInCommon(generation) == true else { return }
                    if let chat = await RootVM.shared.getCustomChatForNavigation(from: chatID, client: client) {
                        loaded.append(chat)
                    }
                }
                guard let self, readsGroupsInCommon(generation) else { return }
                groupsInCommonTask = nil
                for chat in loaded where groupsByID[chat.id] == nil {
                    groupsByID[chat.id] = chat
                    groupsInCommon.append(chat.id)
                }
                groupsInCommonOffset = page.chatIds.last ?? offset
                groupsInCommonHasMore = !page.chatIds.isEmpty && groupsInCommon.count < page.totalCount
                applySnapshot()
            } catch {
                guard let self, readsGroupsInCommon(generation) else { return }
                groupsInCommonTask = nil
                historyError = SharedTab.groupsInCommon.loadFailedText
                applySnapshot()
            }
        }
        if groupsInCommon.isEmpty { applySnapshot() }
    }

    /// The panes' tabs; Gifts shows its first three gifts after its title, as GiftsTabItemComponent does.
    private func sharedTabItems(_ tabs: [SharedTab]) -> [FolderPickerView.Item] {
        tabs.map { tab in
            var item = FolderPickerView.Item(id: tab.rawValue, title: tab.title)
            if tab == .gifts, let giftsPane {
                item.trailingStickers = giftsPane.leadingStickers(3).map { .init(sticker: $0) }
            }
            return item
        }
    }

    private func makeGiftsPaneIfNeeded() {
        guard giftsPane == nil else { return }
        let ownerID: MessageSender =
            switch customChat.type {
            case .bot(let user),
                 .user(let user): .messageSenderUser(.init(userId: user.id))
            case .group,
                 .supergroup: .messageSenderChat(.init(chatId: customChat.id))
            }
        let pane = PeerProfileGiftsPane(ownerID: ownerID, client: client) { [weak self] in
            self?.contextIsCurrent ?? false
        }
        pane.onChange = { [weak self] in
            guard let self else { return }
            if let tabs = availableSharedTabs, tabs.contains(.gifts) {
                sharedTabs.configure(items: sharedTabItems(tabs), selectedID: selectedSharedTab.rawValue)
            }
            guard currentSharedTab == .gifts else { return }
            historyError = giftsPane?.error
            applySnapshot()
        }
        giftsPane = pane
        pane.onNewCollection = { [weak self] giftID, _ in self?.presentCreateGiftCollection(giftIDs: [giftID]) }
        pane.loadCollections()
        // The tab's icons come from the first page, read with the profile as ProfileGiftsContext is.
        pane.loadMore()
    }

    /// The full info's gift count, which shows or hides the Gifts pane.
    private func applyGiftCount(_ count: Int) {
        guard listsGifts, giftCount != count else { return }
        giftCount = count
        updateSharedTabAvailability()
    }

    private func makeSavedChatsPaneIfNeeded() {
        guard savedChatsPane == nil else { return }
        let pane = PeerProfileSavedChatsPane(savedMessages: customChat, client: client)
        pane.onChange = { [weak self] in
            guard let self, contextIsCurrent else { return }
            updateSharedTabAvailability()
            guard currentSharedTab == .savedChats else { return }
            historyError = nil
            applySnapshot()
        }
        savedChatsPane = pane
        pane.loadMore()
    }

    private func makeMembersPaneIfNeeded() {
        guard membersPane == nil else { return }
        let group: PeerProfileMembersPane.Group
        switch customChat.type {
        case .group(let value): group = .basic(value.id)
        case .supergroup(let value): group = .supergroup(value.id)
        case .bot,
             .user: return
        }
        let pane = PeerProfileMembersPane(
            chatID: customChat.id,
            group: group,
            accountID: accountID,
            accountUserID: accountUserID,
            client: client,
            isCurrent: { [weak self] in
                guard let self else { return false }
                return contextIsCurrent && restorationIdentity.readySource == restorationIdentity.origin
            },
        )
        pane.host = self
        pane.onChange = { [weak self] in
            guard let self else { return }
            updateShortMembers()
            guard currentSharedTab == .members else { return }
            historyError = membersPane?.error
            applySnapshot()
        }
        membersPane = pane
    }

    /// PeerInfoData's linkedCommunityData: a supergroup's or a bot's community from its full info, with its chats.
    private func loadCommunity() {
        guard topic == nil else { return }
        let client = client
        let type = customChat.type
        communityTask?.cancel()
        communityTask = Task { [weak self] in
            let id: Int64 =
                switch type {
                case .supergroup(let group):
                    await (try? client.getSupergroupFullInfo(supergroupId: group.id))?.communityId ?? 0
                case .bot(let user):
                    await (try? client.getUserFullInfo(userId: user.id))?.communityId ?? 0
                case .group,
                     .user: 0
                }
            let chatCount: Int? =
                if id != 0 {
                    await (try? client.send(TDNativeRequests.getCommunityFullInfo(communityId: id)))?.chats.count
                } else {
                    nil
                }
            guard let self, !Task.isCancelled, contextIsCurrent else { return }
            communityID = id
            if id != 0 {
                communityView.configure(
                    community: TelegramChatListStore.shared.community(id, clientID: client.id),
                    communityID: id,
                    chatCount: chatCount,
                    client: client,
                )
            }
            communityView.isHidden = id == 0
            view.setNeedsLayout()
        }
    }

    private func updateShortMembers() {
        let items = listsMembers && membersInfoLoaded && !showsMembersPane ? membersPane?.items ?? [] : []
        let shows = items.contains { $0 != PeerProfileMembersPane.addMemberItem }
        if shows, let membersPane {
            shortMembersView.configure(items: items, pane: membersPane, accountID: accountID, client: client)
        }
        shortMembersView.isHidden = !shows
        view.setNeedsLayout()
    }

    private func applyMembersSnapshot(animated: Bool, completion: (() -> Void)?) {
        let items = membersPane?.items ?? []
        let existing = Set(dataSource.snapshot().itemIdentifiers)
        var snapshot = NSDiffableDataSourceSnapshot<Section, Int64>()
        snapshot.appendSections([.messages])
        snapshot.appendItems(items)
        // A reread can change a member's role or presence under the same ID.
        snapshot.reconfigureItems(items.filter(existing.contains))
        dataSource.apply(snapshot, animatingDifferences: animated) { completion?() }
        updateEmptyBackground(isEmpty: items.isEmpty, isLoading: membersPane?.isLoading ?? true)
    }

    private func readsGroupsInCommon(_ generation: UInt64) -> Bool {
        !Task.isCancelled && groupsInCommonGeneration == generation && contextIsCurrent
            && currentSharedTab == .groupsInCommon
    }

    private func applyGroupsSnapshot(animated: Bool, completion: (() -> Void)?) {
        var snapshot = NSDiffableDataSourceSnapshot<Section, Int64>()
        snapshot.appendSections([.messages])
        snapshot.appendItems(groupsInCommon)
        dataSource.apply(snapshot, animatingDifferences: animated) { completion?() }
        updateEmptyBackground(isEmpty: groupsInCommon.isEmpty, isLoading: groupsInCommonTask != nil)
    }

    @objc private func messagePressed() {
        guard opensChatItself, !chatIsBelow else {
            navigationController?.popViewController(animated: true)
            return
        }
        openChat(targetMessageID: nil)
    }

    /// PeerInfoProfileItems' Open App: `openWebApp(… url: "", simple: true, source: .generic,
    /// skipTermsOfService: true)`, the bot's main Web App for its own chat.
    @objc private func openAppPressed() {
        guard contextIsCurrent else { return }
        #if DEBUG
            if Self.probeShowsOpenApp { return webAppLauncher.openProbeMainWebApp(name: customChat.displayTitle) }
        #endif
        guard let user = customChat.user else { return }
        webAppLauncher.openMainWebApp(bot: user, chatID: customChat.id, skipsTerms: true)
    }

    private func openChat(targetMessageID: Int64?) {
        guard contextIsCurrent, navigationController?.topViewController === self else { return }
        let location = ChatLocation(accountID: accountID, chatID: customChat.id, clientID: client.id, topic: topic)
        NavigationStorage.shared.push(.customChat(customChat, location: location, targetMessageID: targetMessageID))
    }

    private func openChatSearch() {
        guard contextIsCurrent, let navigationController, navigationController.topViewController === self else {
            return
        }
        let location = ChatLocation(accountID: accountID, chatID: customChat.id, clientID: client.id, topic: topic)
        let controller = ChatViewController(customChat: customChat, location: location)
        navigationController.pushViewController(controller, animated: true)
        if let coordinator = navigationController.transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { _ in controller.beginMessageSearch() }
        } else {
            controller.beginMessageSearch()
        }
    }

    @objc private func membersPressed() {
        guard contextIsCurrent else { return }
        if case .supergroup = customChat.type, !currentSupergroupCanGetMembers { return }
        guard let source = membersSource(administrators: false) else { return }
        pushMembers(source)
    }

    private func membersSource(administrators: Bool) -> PeerProfileMembersViewController.Source? {
        switch customChat.type {
        case .group(let group):
            administrators
                ? .administrators(chatID: customChat.id, group: .basic(group.id))
                : .basicGroup(chatID: customChat.id, id: group.id)
        case .supergroup(let group):
            administrators
                ? .administrators(chatID: customChat.id, group: .supergroup(group.id))
                : .supergroup(chatID: customChat.id, id: group.id)
        case .bot,
             .user:
            nil
        }
    }

    private func pushMembers(_ source: PeerProfileMembersViewController.Source) {
        let child = PeerProfileMembersViewController(
            accountID: accountID,
            accountUserID: accountUserID,
            client: client,
            source: source,
            title: profileTitle(),
        )
        child.attach(to: self)
        membersChild = child
        navigationController?.pushViewController(child, animated: true)
    }

    @objc private func administratorsPressed() {
        guard contextIsCurrent, let source = membersSource(administrators: true) else { return }
        pushMembers(source)
    }

    @objc private func infoTapped(_ gesture: UITapGestureRecognizer) {
        guard contextIsCurrent, let label = gesture.view as? UILabel else { return }
        if label === bioLabel {
            openBioMenu()
        } else if let detail = detailText(at: gesture.location(in: label)) {
            if detail.hasPrefix("@") {
                openUsernameMenu(String(detail.dropFirst()))
            } else if detail.hasPrefix("+") {
                openPhoneMenu(detail)
            }
        }
    }

    /// The part of the details line under a point: the line is laid out as the label draws it, and the separators
    /// belong to neither side.
    private func detailText(at point: CGPoint) -> String? {
        guard let text = detailsLabel.text, !text.isEmpty else { return nil }
        let storage = NSTextStorage(attributedString: NSAttributedString(string: text, attributes: [
            .font: detailsLabel.font as Any,
            .paragraphStyle: {
                let style = NSMutableParagraphStyle()
                style.alignment = detailsLabel.textAlignment
                return style
            }(),
        ]))
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: detailsLabel.bounds.size)
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = detailsLabel.numberOfLines
        container.lineBreakMode = detailsLabel.lineBreakMode
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let used = layout.usedRect(for: container)
        let offset = CGPoint(x: 0, y: (detailsLabel.bounds.height - used.height) / 2)
        let location = CGPoint(x: point.x - offset.x, y: point.y - offset.y)
        var fraction = CGFloat.zero
        let index = layout.characterIndex(
            for: location,
            in: container,
            fractionOfDistanceBetweenInsertionPoints: &fraction,
        )
        var start = 0
        for detail in currentDetailTexts {
            let length = (detail as NSString).length
            if index >= start, index < start + length { return detail }
            start += length + (" · " as NSString).length
        }
        return nil
    }

    /// openBioContextMenu: Edit Bio on My Profile, Copy, and Translate for a bio in a language the user doesn't read.
    private func openBioMenu() {
        let bio = currentBioText
        guard !bio.isEmpty else { return }
        var actions = [TelegramContextMenuAction]()
        if isMyProfile {
            actions.append(TelegramContextMenuAction(
                title: L10n.telegram("MyProfile.BioActionEdit"),
                image: UIImage(systemName: "pencil"),
            ) { [weak self] in self?.editPressed() })
        }
        let isUser = customChat.user != nil
        actions.append(TelegramContextMenuAction(
            title: L10n.telegram(isUser ? "MyProfile.BioActionCopy" : "ChannelProfile.AboutActionCopy"),
            image: UIImage(systemName: "doc.on.doc"),
        ) { [weak self] in
            UIPasteboard.general.string = bio
            self?.showInfoToast(L10n.telegram(isUser ? "MyProfile.ToastBioCopied" : "ChannelProfile.ToastAboutCopied"))
        })
        if let language = MessageTranslation.translatableLanguage(of: bio) {
            actions.append(TelegramContextMenuAction(
                title: L10n.telegram("Conversation.ContextMenuTranslate"),
                image: UIImage(systemName: "translate"),
            ) { [weak self] in
                guard let self else { return }
                MessageTranslationViewController.present(
                    text: FormattedText(entities: [], text: bio),
                    sourceLanguage: language,
                    canCopy: true,
                    from: self,
                    onCopied: { [weak self] in self?.showInfoToast(L10n.telegram("Conversation.TextCopied")) },
                )
            })
        }
        presentTelegramContextMenu(sourceView: bioLabel, actions: actions, presentationStyle: .menuOnly)
    }

    /// openUsernameContextMenu: Edit Username on My Profile, then Copy Username and the username's QR Code.
    private func openUsernameMenu(_ username: String) {
        var actions = [TelegramContextMenuAction]()
        if isMyProfile {
            actions.append(TelegramContextMenuAction(
                title: L10n.telegram("MyProfile.UsernameActionEdit"),
                image: UIImage(systemName: "pencil"),
            ) { [weak self] in
                self?.navigationController?.pushViewController(UsernameSetupViewController(), animated: true)
            })
        }
        actions.append(TelegramContextMenuAction(
            title: L10n.telegram("MyProfile.UsernameActionCopy"),
            image: UIImage(systemName: "doc.on.doc"),
        ) { [weak self] in
            UIPasteboard.general.string = "@\(username)"
            self?.showInfoToast(L10n.telegram("Conversation.UsernameCopied"))
        })
        // The username row's QR icon (openQrCode): ChatQrCodeScreen for the username's link.
        actions.append(TelegramContextMenuAction(
            title: L10n.telegram("PeerInfo.QRCode.Title"),
            image: UIImage(systemName: "qrcode"),
        ) { [weak self] in
            guard let self else { return }
            let screen = PeerQRCodeViewController(
                username: username,
                peer: SettingsPeer(chat: customChat.chat),
                client: client,
                accountID: accountID,
            )
            navigationController?.pushViewController(screen, animated: true)
        })
        presentTelegramContextMenu(sourceView: detailsLabel, actions: actions, presentationStyle: .menuOnly)
    }

    /// openPhone: Phone Call for someone else's number (BetterTG has no Telegram calls), then Copy Number. Telegram's
    /// Change Number on My Profile is left out: BetterTG has no flow for it.
    private func openPhoneMenu(_ phone: String) {
        var actions = [TelegramContextMenuAction]()
        let digits = phone.filter { $0.isNumber || $0 == "+" }
        if !isSelfProfile, !phone.hasPrefix("+888"), let url = URL(string: "tel:\(digits)") {
            actions.append(TelegramContextMenuAction(
                title: L10n.telegram("UserInfo.PhoneCall"),
                image: UIImage(systemName: "phone"),
            ) { UIApplication.shared.open(url) })
        }
        actions.append(TelegramContextMenuAction(
            title: L10n.telegram("MyProfile.PhoneActionCopy"),
            image: UIImage(systemName: "doc.on.doc"),
        ) { [weak self] in
            UIPasteboard.general.string = phone
            self?.showInfoToast(L10n.telegram("Conversation.PhoneCopied"))
        })
        presentTelegramContextMenu(sourceView: detailsLabel, actions: actions, presentationStyle: .menuOnly)
    }

    /// UndoOverlayController's `.copy` toast.
    private func showInfoToast(_ text: String) {
        TelegramUndoToast.show(text: text, in: view, bottomInset: 12, undo: nil)
    }

    @objc private func editPressed() {
        guard contextIsCurrent else { return }
        if customChat.user == nil, isChatAdministrator || infoPermission.canChangeInfo {
            let isChannel =
                if case .supergroup(let group) = customChat.type {
                    group.isChannel
                } else {
                    false
                }
            navigationController?.pushViewController(ChatManagementViewController(
                chatID: customChat.id,
                isChannel: isChannel,
                accountID: accountID,
                accountUserID: accountUserID,
                openMembers: { [weak self] in self?.membersPressed() },
            ), animated: true)
            return
        }
        if let user = customChat.user, user.id != accountUserID, user.isContact {
            let editor = PeerContactEditViewController(user: user)
            editor.onDeleted = { [weak self] in
                guard let self else { return }
                showInfoToast(L10n.telegram("Conversation.DeletedFromContacts", profileTitle()).withoutTelegramMarkup)
            }
            navigationController?.pushViewController(editor, animated: true)
            return
        }
        let mode: PeerProfileEditViewController.Mode
        if let user = customChat.user, user.id == accountUserID {
            mode = .selfProfile(
                userID: user.id,
                firstName: user.firstName,
                lastName: user.lastName,
                bio: currentBioText,
            )
        } else {
            guard infoPermission.canChangeInfo else { return }
            mode = .chat(
                chatID: customChat.id,
                title: currentChatTitle,
                description: currentBioText,
            )
        }
        let editor = PeerProfileEditViewController(
            accountID: accountID,
            accountUserID: accountUserID,
            mode: mode,
        )
        editorRetention.editor = editor
        navigationController?.pushViewController(editor, animated: true)
    }

    /// SparseItemGrid's pinch: spreading the fingers shows fewer, larger photos and videos to a row, pinching more.
    @objc private func mediaPinched(_ gesture: UIPinchGestureRecognizer) {
        guard currentSharedTab == .media, gesture.state == .changed else { return }
        let columns =
            if gesture.scale > 1.3, mediaColumns > 2 {
                mediaColumns - 1
            } else if gesture.scale < 0.75, mediaColumns < 12 {
                mediaColumns + 1
            } else {
                mediaColumns
            }
        guard columns != mediaColumns else { return }
        gesture.scale = 1
        mediaColumns = columns
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.25) {
            self.collectionView.collectionViewLayout.invalidateLayout()
            self.collectionView.layoutIfNeeded()
        }
    }

    @objc private func retrySharedMedia() {
        sharedMessageRefresh?.retry()
        loadMore()
    }

    @objc private func searchPressed() {
        onSearch?()
    }

    /// Telegram's Mute and More header buttons, read from the chat's current settings.
    @objc private func morePressed() {
        guard moreMenuTask == nil, presentedViewController == nil else { return }
        let scope = ChatListActionAuthority().scope(owner: self)
        let client = client
        guard scope.isCurrent, client.id == TDLib.shared.activeClient.id else { return }
        let chatID = customChat.id
        moreMenuTask = Task { [weak self] in
            let chat = try? await client.getChat(chatId: chatID)
            var botInfo: TDNativeBotInfo?
            if case .bot(let user) = await MainActor.run(body: { self?.customChat.type }) {
                botInfo = try? await client.getUserFullInfo(userId: user.id).botInfo
            }
            guard let self else { return }
            moreMenuTask = nil
            guard let chat, scope.isCurrent, presentedViewController == nil else { return }
            let menu = PeerProfileMoreMenu(
                customChat: customChat,
                chat: chat,
                client: client,
                canChangeInfo: infoPermission.canChangeInfo,
                canGetStatistics: currentCanGetStatistics,
                scope: scope,
                botInfo: botInfo,
                host: self,
            )
            presentTelegramContextMenu(
                sourceView: moreActionButton, actions: menu.actions(), presentationStyle: .sourceMorph,
            )
        }
    }
}

// MARK: TelegramTransitionReadiness

extension PeerProfileViewController: TelegramTransitionReadiness {
    /// PeerInfoScreen's `ready`: the push waits for the header's avatar photo and emoji status, so the profile comes
    /// in with them.
    func whenReadyForTransition(_ ready: @escaping () -> Void) {
        let group = DispatchGroup()
        group.enter()
        avatarView.whenImageShown { group.leave() }
        group.enter()
        titleStatusView.whenShown { group.leave() }
        group.notify(queue: .main, execute: ready)
    }
}

// MARK: - SharedMediaGridCell

final class SharedMediaGridCell: UICollectionViewCell {
    static let reuseIdentifier = "SharedMediaGridCell"

    #if DEBUG
        var debugThumbnailLoader: ((Message, TDImageLoadingView) -> Void)?
        var debugHasRawImage: Bool { imageView.image != nil }
        var debugHasCover: Bool { cover != nil }
    #endif

    private let imageView = TDImageLoadingView()
    /// PeerInfoGifPaneNode plays the pane's GIFs in place, muted and looping.
    private let animationView = InlineAnimationMediaView()
    /// PeerInfoVisualMediaPaneNode's DurationLayer: a video's length, or on a narrow tile the play circle.
    private let durationLabel = UILabel()
    private let minPlayView = UIImageView()
    private var videoDuration: Int?
    private var representedMessage: Message?
    private var loadingIsPaused = false
    private var context: MediaGalleryPlaybackContext?
    private var permit: MediaRevealPermit?
    private var subscriptions = Set<AnyCancellable>()
    private var cover: MediaConcealmentView?
    private var renderGeneration = UUID()
    private var renderedAllowsPixels = false

    private var allowsPixels: Bool {
        guard let representedMessage, let context else { return false }
        if MediaRevealSession.Key(message: representedMessage) == nil {
            // No reveal session covers these items: only an unspoilered preview shows its pixels.
            return context.isCurrent && SharedMediaGridPreview(message: representedMessage)?.hasSpoiler == false
        }
        guard permit?.matches(context) == true else { return false }
        return MediaRevealPermit.allows(representedMessage, permit: permit, requiresPermit: true)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        contentView.addSubview(imageView)
        animationView.translatesAutoresizingMaskIntoConstraints = false
        animationView.fillsBounds = true
        animationView.isUserInteractionEnabled = false
        animationView.isAccessibilityElement = false
        animationView.isHidden = true
        contentView.addSubview(animationView)
        durationLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        durationLabel.textColor = .white
        durationLabel.layer.shadowColor = UIColor.black.cgColor
        durationLabel.layer.shadowOpacity = 0.5
        durationLabel.layer.shadowRadius = 1.25
        durationLabel.layer.shadowOffset = .zero
        durationLabel.isHidden = true
        contentView.addSubview(durationLabel)
        minPlayView.image = UIImage(
            systemName: "play.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 8, weight: .bold),
        )
        minPlayView.tintColor = .white
        minPlayView.contentMode = .center
        minPlayView.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        minPlayView.layer.cornerRadius = 10
        minPlayView.isHidden = true
        contentView.addSubview(minPlayView)
        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            animationView.topAnchor.constraint(equalTo: contentView.topAnchor),
            animationView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            animationView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            animationView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }

    /// DurationLayer's place: its image's corner 3 pt from the tile's bottom right, the text 6 pt and 2 pt inside
    /// it; under 80 pt wide the 20 pt circle instead; both scaled down on a tile under 74 pt tall.
    override func layoutSubviews() {
        super.layoutSubviews()
        let size = contentView.bounds.size
        let isMin = size.width < 80 || videoDuration == -1
        let factor = min(1, size.height / 74)
        durationLabel.isHidden = videoDuration == nil || isMin
        minPlayView.isHidden = videoDuration == nil || !isMin
        let corner = CGPoint(x: size.width - 3, y: size.height - 3)
        durationLabel.transform = .identity
        durationLabel.sizeToFit()
        let text = durationLabel.bounds.size
        durationLabel.center = CGPoint(x: corner.x - 6 - text.width / 2, y: corner.y - 2 - text.height / 2)
        minPlayView.transform = .identity
        minPlayView.bounds = CGRect(x: 0, y: 0, width: 20, height: 20)
        minPlayView.center = CGPoint(x: corner.x - 10, y: corner.y - 10)
        for badge in [durationLabel, minPlayView] {
            // The layer scales about the corner.
            let offset = CGPoint(x: badge.center.x - corner.x, y: badge.center.y - corner.y)
            badge.center = CGPoint(x: corner.x + offset.x * factor, y: corner.y + offset.y * factor)
            badge.transform = CGAffineTransform(scaleX: factor, y: factor)
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageView.cancel()
        imageView.image = nil
        imageView.alpha = 1
        stopAnimation()
        representedMessage = nil
        loadingIsPaused = false
        subscriptions.removeAll()
        context = nil
        permit = nil
        cover?.removeFromSuperview()
        cover = nil
        renderedAllowsPixels = false
        renderGeneration = UUID()
        accessibilityLabel = nil
    }

    func configure(message: Message, context: MediaGalleryPlaybackContext?, permit: MediaRevealPermit?) {
        contentView.isHidden = false
        accessibilityElementsHidden = false
        subscriptions.removeAll()
        representedMessage = message
        self.context = context
        self.permit = permit
        loadingIsPaused = false
        permit?.revisionChanges.sink { [weak self] in self?.render() }.store(in: &subscriptions)
        context?.clientChanges
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.context?.isCurrent != true else { return }
                render()
            }
            .store(in: &subscriptions)
        isAccessibilityElement = true
        accessibilityTraits = .button
        render()
    }

    func refreshRevealState() {
        guard representedMessage != nil, renderedAllowsPixels != allowsPixels else { return }
        render()
    }

    func pauseLoading() {
        guard representedMessage != nil else { return }
        loadingIsPaused = true
        imageView.cancel()
        stopAnimation()
    }

    func resumeLoading() {
        guard loadingIsPaused, representedMessage != nil else { return }
        loadingIsPaused = false
        render()
    }

    func transitionTarget(
        for messageID: Int64,
        validation additionalValidation: @escaping () -> Bool,
    ) -> MediaGalleryTransitionTarget? {
        guard let message = representedMessage, message.id == messageID,
              permit?.isCurrent == true, context?.isCurrent == true else { return nil }
        let generation = renderGeneration
        let usesImage = renderedAllowsPixels
        let source: UIView = cover ?? (animationView.isHidden ? imageView : animationView)
        return MediaGalleryTransitionTarget(
            messageID: messageID,
            sourceView: source,
            snapshotFactory: { [weak imageView] in
                usesImage
                    ? imageView?.makeImageSnapshot(contentMode: .scaleAspectFill)
                    : MediaConcealmentView(message: message)
            },
            validation: { [weak self] in
                guard let self else { return false }
                return representedMessage?.id == messageID && renderGeneration == generation
                    && permit?.isCurrent == true && context?.isCurrent == true
                    && (!usesImage || allowsPixels) && window != nil
                    && additionalValidation()
            },
        )
    }

    private func stopAnimation() {
        animationView.prepareForReuse()
        animationView.isHidden = true
    }

    private func render() {
        guard let message = representedMessage else { return }
        renderGeneration = UUID()
        imageView.cancel()
        imageView.image = nil
        stopAnimation()
        cover?.removeFromSuperview()
        cover = nil
        renderedAllowsPixels = allowsPixels
        videoDuration = nil
        if renderedAllowsPixels {
            accessibilityLabel = "\(MessageTextSpoilerPresentation.summary(for: message)), \(profileDateString(message.date))"
            accessibilityHint = L10n.betterTG("Accessibility.OpenMedia")
            if !loadingIsPaused { loadThumbnail(for: message) }
        } else {
            let cover = MediaConcealmentView(message: message)
            cover.isUserInteractionEnabled = false
            cover.isAccessibilityElement = false
            cover.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(cover)
            NSLayoutConstraint.activate([
                cover.topAnchor.constraint(equalTo: contentView.topAnchor),
                cover.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                cover.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                cover.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            ])
            self.cover = cover
            accessibilityLabel = cover.accessibilityLabel
            accessibilityHint = permit?.key.isSecret == true ? nil : L10n.betterTG("Accessibility.OpenMedia")
        }
    }

    private func loadThumbnail(for message: Message) {
        guard allowsPixels else { return }
        #if DEBUG
            if let debugThumbnailLoader {
                debugThumbnailLoader(message, imageView)
                return
            }
        #endif
        guard let context, let client = context.client, let accountID = context.location.accountID else { return }
        switch message.content {
        case .messagePhoto(let photo):
            if let size = photo.photo.sizes.getSize(.yBox) ?? photo.photo.sizes.first {
                imageView.load(
                    file: size.photo,
                    placeholderData: photo.photo.minithumbnail?.data,
                    accountID: accountID,
                    client: client,
                )
            } else {
                imageView.loadPlaceholder(data: photo.photo.minithumbnail?.data, client: client)
            }
        case .messageVideo(let video):
            if let thumbnail = video.video.thumbnail {
                imageView.load(
                    file: thumbnail.file,
                    placeholderData: video.video.minithumbnail?.data,
                    maximumPixelSize: 480,
                    accountID: accountID,
                    client: client,
                )
            } else {
                imageView.loadPlaceholder(data: video.video.minithumbnail?.data, client: client)
            }
            // stringForDuration.
            let duration = video.video.duration
            videoDuration = duration
            durationLabel.text = duration >= 3600
                ? String(format: "%d:%02d:%02d", duration / 3600, duration / 60 % 60, duration % 60)
                : String(format: "%d:%02d", duration / 60, duration % 60)
            setNeedsLayout()
        case .messageAnimation(let animation):
            if let thumbnail = animation.animation.thumbnail {
                imageView.load(
                    file: thumbnail.file,
                    placeholderData: animation.animation.minithumbnail?.data,
                    maximumPixelSize: 480,
                    accountID: accountID,
                    client: client,
                )
            } else {
                imageView.loadPlaceholder(data: animation.animation.minithumbnail?.data, client: client)
            }
            animationView.isHidden = false
            animationView.configure(animation: animation.animation, displaySize: nil, client: client)
            animationView.setPlaybackVisible(true)
        default:
            if let preview = SharedMediaGridPreview(message: message) {
                if let file = preview.file {
                    imageView.load(
                        file: file,
                        placeholderData: preview.minithumbnail,
                        maximumPixelSize: 480,
                        accountID: accountID,
                        client: client,
                    )
                } else {
                    imageView.loadPlaceholder(data: preview.minithumbnail, client: client)
                }
                // A video whose length isn't known shows the play circle.
                videoDuration = preview.isVideo ? -1 : nil
                setNeedsLayout()
            } else {
                imageView.loadPlaceholder(data: nil, origin: nil)
            }
        }
    }
}

// MARK: - SharedLink

/// The link a Links row opens: the first URL in the text, a text link (concealed behind other text), or the link
/// preview's page.
struct SharedLink {
    let url: URL
    let isConcealed: Bool

    init?(message: Message) {
        let presentation = MessageContentPresentation.make(message)
        if let text = presentation.formattedText {
            for entity in text.entities {
                switch entity.type {
                case .textEntityTypeTextUrl(let value):
                    if let url = getUrl(from: value.url) {
                        self.init(url: url, isConcealed: true)
                        return
                    }
                case .textEntityTypeUrl:
                    let utf16 = text.text.utf16
                    guard entity.offset >= 0, entity.length > 0, entity.offset + entity.length <= utf16.count
                    else { continue }
                    let range = stringRange(for: text.text, start: entity.offset, length: entity.length)
                    if let url = getUrl(from: String(text.text[range])) {
                        self.init(url: url, isConcealed: false)
                        return
                    }
                default:
                    continue
                }
            }
        }
        if case .messageText(let value) = message.content, let preview = value.linkPreview,
           let url = getUrl(from: preview.url)
        {
            self.init(url: url, isConcealed: false)
            return
        }
        return nil
    }

    private init(url: URL, isConcealed: Bool) {
        self.url = url
        self.isConcealed = isConcealed
    }
}

// MARK: - SharedCellSignature

/// The parts of a shared item its cell draws: readiness, the revision and the media it reveals.
private struct SharedCellSignature: Equatable {
    let ready: Bool
    let editDate: Int
    let contentType: Int
    let revealKey: MediaRevealSession.Key?

    @MainActor init(message: Message, ready: Bool) {
        self.ready = ready
        self.editDate = message.editDate
        self.contentType = Int(message.content.constructorID)
        self.revealKey = MediaRevealSession.Key(message: message)
    }
}

// MARK: - SharedMediaGridPreview

/// The picture of a photo and video index item that is neither a photo nor a video message: the first photo, video or
/// animation block of a rich message, or the first item of paid media. Telegram's grid likewise shows a message's
/// first image or file (`PeerInfoVisualMediaPaneNode`, `message.effectiveMedia`).
struct SharedMediaGridPreview {
    let file: File?
    let minithumbnail: Data?
    let isVideo: Bool
    let hasSpoiler: Bool

    init?(message: Message) {
        switch message.content {
        case .messageRichMessage(let rich):
            guard let preview = Self.first(in: rich.message.blocks, depth: 0) else { return nil }
            self = preview
        case .messagePaidMedia(let paid):
            guard let media = paid.media.first else { return nil }
            switch media {
            case .paidMediaPhoto(let value):
                self = Self(photo: value.photo, hasSpoiler: false)
            case .paidMediaVideo(let value):
                self = Self(
                    file: value.video.thumbnail?.file, minithumbnail: value.video.minithumbnail?.data, isVideo: true,
                    hasSpoiler: false,
                )
            case .paidMediaPreview(let value):
                self = Self(
                    file: nil,
                    minithumbnail: value.minithumbnail?.data,
                    isVideo: value.duration > 0,
                    hasSpoiler: false,
                )
            case .paidMediaUnsupported:
                return nil
            }
        default:
            return nil
        }
    }

    private init(file: File?, minithumbnail: Data?, isVideo: Bool, hasSpoiler: Bool) {
        self.file = file
        self.minithumbnail = minithumbnail
        self.isVideo = isVideo
        self.hasSpoiler = hasSpoiler
    }

    private init(photo: Photo, hasSpoiler: Bool) {
        self.init(
            file: (photo.sizes.getSize(.yBox) ?? photo.sizes.first)?.photo, minithumbnail: photo.minithumbnail?.data,
            isVideo: false, hasSpoiler: hasSpoiler,
        )
    }

    static func opensGallery(_ message: Message) -> Bool {
        switch message.content {
        case .messagePhoto,
             .messageVideo: true
        default: false
        }
    }

    private static func first(in blocks: [TDNativePageBlock], depth: Int) -> Self? {
        guard depth < 16 else { return nil }
        for block in blocks.prefix(64) {
            let preview: Self? =
                switch block {
                case .pageBlockPhoto(let value):
                    value.photo.map { Self(photo: $0, hasSpoiler: value.hasSpoiler) }
                case .pageBlockVideo(let value):
                    value.video.map {
                        Self(
                            file: $0.thumbnail?.file, minithumbnail: $0.minithumbnail?.data, isVideo: true,
                            hasSpoiler: value.hasSpoiler,
                        )
                    }
                case .pageBlockAnimation(let value):
                    value.animation.map {
                        Self(
                            file: $0.thumbnail?.file, minithumbnail: $0.minithumbnail?.data, isVideo: true,
                            hasSpoiler: value.hasSpoiler,
                        )
                    }
                case .pageBlockCover(let value): first(in: [value.cover], depth: depth + 1)
                case .pageBlockCollage(let value): first(in: value.blocks, depth: depth + 1)
                case .pageBlockSlideshow(let value): first(in: value.blocks, depth: depth + 1)
                case .pageBlockEmbeddedPost(let value): first(in: value.blocks, depth: depth + 1)
                default: nil
                }
            if let preview { return preview }
        }
        return nil
    }
}

// MARK: - SharedMediaPendingCell

/// Actual loading/error state. No seed text, thumbnail, file or reveal capability enters this cell.
final class SharedMediaPendingCell: UICollectionViewCell {
    static let reuseIdentifier = "SharedMediaPendingCell"

    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .secondarySystemBackground
        contentView.clipsToBounds = true
        label.font = .preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel
        label.numberOfLines = 2
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }

    func configure(state: PeerProfileSharedMessageRefresh.State) {
        contentView.isHidden = false
        accessibilityElementsHidden = false
        label.text = state == .retry
            ? L10n.betterTG("Profile.RefreshFailedMultiline")
            : L10n.betterTG("Profile.LoadingMessage")
        isAccessibilityElement = true
        accessibilityLabel = label.text
        accessibilityTraits = state == .retry ? .button : .staticText
    }
}

// MARK: - SharedMediaRowCell

final class SharedMediaRowCell: UICollectionViewCell, SharedSelectableRow {
    static let reuseIdentifier = "SharedMediaRowCell"

    var selectionLeadingConstraints = [(constraint: NSLayoutConstraint, base: CGFloat)]()

    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let progressView = UIProgressView(progressViewStyle: .default)

    override init(frame: CGRect) {
        super.init(frame: frame)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.tintColor = .systemBlue
        iconView.contentMode = .center
        contentView.addSubview(iconView)
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.lineBreakMode = .byTruncatingMiddle
        subtitleLabel.font = .preferredFont(forTextStyle: .caption1)
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = .secondaryLabel
        progressView.isHidden = true
        let labels = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel, progressView])
        labels.translatesAutoresizingMaskIntoConstraints = false
        labels.axis = .vertical
        labels.spacing = 2
        contentView.addSubview(labels)
        NSLayoutConstraint.activate([
            selectionLeading(iconView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 8)),
            iconView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 40),
            iconView.heightAnchor.constraint(equalToConstant: 40),
            labels.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            labels.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),
            labels.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            labels.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
        ])
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }

    func configurePending(state: PeerProfileSharedMessageRefresh.State) {
        contentView.isHidden = false
        accessibilityElementsHidden = false
        setDownloadProgress(nil)
        titleLabel.text = state == .retry
            ? L10n.betterTG("Profile.RefreshFailed")
            : L10n.betterTG("Profile.LoadingMessage")
        subtitleLabel.text = state == .retry ? L10n.betterTG("Profile.TapToRetry") : " "
        iconView.image = UIImage(systemName: state == .retry ? "arrow.clockwise" : "clock")
        isAccessibilityElement = true
        accessibilityTraits = state == .retry ? .button : .staticText
        accessibilityLabel = state == .retry
            ? L10n.betterTG("Profile.RefreshFailedTapToRetry")
            : L10n.betterTG("Profile.LoadingMessage")
    }

    func configure(message: Message) {
        contentView.isHidden = false
        accessibilityElementsHidden = false
        setDownloadProgress(nil)
        let presentation = MessageContentPresentation.make(message)
        titleLabel.text = presentation.summary
        // A voice or video message shows its length after the date, as Telegram's Voice pane does.
        let duration: Int? =
            switch message.content {
            case .messageVoiceNote(let value): value.voiceNote.duration
            case .messageVideoNote(let value): value.videoNote.duration
            default: nil
            }
        let date = profileDateString(message.date)
        let subtitle = duration.map { "\(date) · \(String(format: "%d:%02d", $0 / 60, $0 % 60))" } ?? date
        subtitleLabel.text = subtitle
        iconView.image = UIImage(systemName: icon(for: message.content))
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = "\(presentation.summary), \(subtitle)"
    }

    /// A file downloading to open or play; nil hides the bar.
    func setDownloadProgress(_ progress: Float?) {
        progressView.isHidden = progress == nil
        progressView.progress = progress ?? 0
        accessibilityValue = progress.map { L10n.betterTG("Accessibility.PercentDownloaded", Int($0 * 100)) }
    }

    private func icon(for content: MessageContent) -> String {
        switch content {
        case .messageDocument: "doc.fill"
        case .messageAudio: "music.note"
        case .messageVoiceNote: "mic.fill"
        case .messageVideoNote: "video.circle.fill"
        default: "link"
        }
    }
}

// MARK: - SharedGroupRowCell

/// A group shared with the user, after Telegram's ContactsPeerItem in the Groups pane.
final class SharedGroupRowCell: UICollectionViewCell {
    static let reuseIdentifier = "SharedGroupRowCell"

    private let avatarView = ProfileAvatarView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        avatarView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(avatarView)
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.font = .preferredFont(forTextStyle: .caption1)
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = .secondaryLabel
        let labels = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        labels.translatesAutoresizingMaskIntoConstraints = false
        labels.axis = .vertical
        labels.spacing = 2
        contentView.addSubview(labels)
        NSLayoutConstraint.activate([
            contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 56),
            avatarView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 8),
            avatarView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            avatarView.widthAnchor.constraint(equalToConstant: 40),
            avatarView.heightAnchor.constraint(equalToConstant: 40),
            labels.leadingAnchor.constraint(equalTo: avatarView.trailingAnchor, constant: 12),
            labels.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),
            labels.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            labels.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: 8),
            labels.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -8),
        ])
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        avatarView.prepareForReuse()
    }

    func configure(chat: CustomChat, subtitle: String?, accountID: UUID, client: TDLibClient) {
        titleLabel.text = chat.displayTitle
        subtitleLabel.text = subtitle
        subtitleLabel.isHidden = subtitle == nil
        avatarView.configure(
            file: chat.chat.photo?.small,
            minithumbnail: chat.chat.photo?.minithumbnail,
            placeholder: chat.telegramAvatarPlaceholder,
            accountID: accountID,
            client: client,
        )
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = [chat.displayTitle, subtitle].compactMap(\.self).joined(separator: ", ")
    }
}

// MARK: - ProfileDateFormatting

private enum ProfileDateFormatting {
    static let style = Date.FormatStyle(date: .abbreviated, time: .omitted)
}

func profileDateString(_ timestamp: Int) -> String {
    Date(timeIntervalSince1970: TimeInterval(timestamp)).formatted(ProfileDateFormatting.style)
}

/// A collection's background that lays its one view out below a top inset, as a header row leaves room for.
// MARK: - ProfilePhotoIndicatorView

/// PeerInfoAvatarListContainerNode's strip over an expanded photo: a segment for each photo, the current one white.
private final class ProfilePhotoIndicatorView: UIView {
    private var segments = [UIView]()
    private var current = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !segments.isEmpty else { return }
        let spacing: CGFloat = 4
        let width = (bounds.width - spacing * CGFloat(segments.count - 1)) / CGFloat(segments.count)
        for (index, segment) in segments.enumerated() {
            segment.frame = CGRect(x: CGFloat(index) * (width + spacing), y: 0, width: width, height: bounds.height)
        }
    }

    func configure(count: Int, current: Int) {
        if segments.count != count {
            segments.forEach { $0.removeFromSuperview() }
            segments = (0..<count).map { _ in
                let segment = UIView()
                segment.layer.cornerRadius = 1
                addSubview(segment)
                return segment
            }
        }
        self.current = current
        isHidden = count < 2
        for (index, segment) in segments.enumerated() {
            segment.backgroundColor = index == current ? .white : UIColor.white.withAlphaComponent(0.3)
        }
        setNeedsLayout()
    }
}

// MARK: - ProfileExpandedNameView

/// PeerInfoHeaderNode's expanded title: the name in white and the status under it at the photo's bottom left, over a
/// gradient that darkens the photo's bottom.
private final class ProfileExpandedNameView: UIView {
    private let gradient = CAGradientLayer()
    private let titleLabel = UILabel()
    private let statusLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        gradient.colors = [UIColor.black.withAlphaComponent(0).cgColor, UIColor.black.withAlphaComponent(0.45).cgColor]
        layer.addSublayer(gradient)
        titleLabel.font = .systemFont(ofSize: 24, weight: .semibold)
        titleLabel.textColor = .white
        statusLabel.font = .systemFont(ofSize: 17)
        statusLabel.textColor = UIColor.white.withAlphaComponent(0.75)
        let stack = UIStackView(arrangedSubviews: [titleLabel, statusLabel])
        stack.axis = .vertical
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 48),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
        ])
    }

    @available(*, unavailable) required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        CATransaction.commit()
    }

    func configure(title: String, status: String?) {
        titleLabel.text = title
        statusLabel.text = status
        statusLabel.isHidden = status == nil
    }
}

// MARK: - ProfileCoverView

/// PeerInfoCoverComponent's background for a profile colour: the secondary colour above, then a gradient from it down
/// to the main colour at the header's bottom.
private final class ProfileCoverView: UIView {
    /// The gradient's height, measured up from the bottom.
    var gradientHeight: CGFloat = 0 {
        didSet { setNeedsLayout() }
    }

    private let gradient = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        gradient.startPoint = CGPoint(x: 0.5, y: 1)
        gradient.endPoint = CGPoint(x: 0.5, y: 0)
        layer.addSublayer(gradient)
    }

    @available(*, unavailable) required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let height = min(bounds.height, max(0, gradientHeight))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = CGRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
        CATransaction.commit()
    }

    func configure(main: UIColor, secondary: UIColor) {
        backgroundColor = secondary
        gradient.colors = [main.cgColor, secondary.cgColor]
    }
}

// MARK: - TopInsetBackgroundView

private final class TopInsetBackgroundView: UIView {
    private let content: UIView
    private let topInset: CGFloat

    init(content: UIView, topInset: CGFloat) {
        self.content = content
        self.topInset = topInset
        super.init(frame: .zero)
        addSubview(content)
    }

    @available(*, unavailable) required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        content.frame = CGRect(x: 0, y: topInset, width: bounds.width, height: max(0, bounds.height - topInset))
    }
}

// MARK: - SharedSelectableRow

/// A shared list row that steps aside for PeerInfoScreen's selection check, as ListMessageItem's leading check does.
@MainActor protocol SharedSelectableRow: UICollectionViewCell {
    var selectionLeadingConstraints: [(constraint: NSLayoutConstraint, base: CGFloat)] { get set }
}

extension SharedSelectableRow {
    /// Records a constraint that holds the row's content to its leading edge.
    func selectionLeading(_ constraint: NSLayoutConstraint) -> NSLayoutConstraint {
        selectionLeadingConstraints.append((constraint, constraint.constant))
        return constraint
    }

    func setSelectionInset(_ inset: CGFloat) {
        for (constraint, base) in selectionLeadingConstraints {
            constraint.constant = base + inset
        }
    }
}

extension UICollectionViewCell {
    /// The room a row's content moves aside for its leading check.
    static let sharedSelectionRowInset: CGFloat = 40

    private static let selectionMarkTag = 0x5E1EC7

    /// PeerInfoScreen's selection check over a shared item: at a grid tile's top right, at a row's trailing edge.
    func setSharedSelectionMark(isSelecting: Bool, isSelected: Bool, isGrid: Bool) {
        let mark = contentView.viewWithTag(Self.selectionMarkTag) as? UIImageView ?? {
            let view = UIImageView()
            view.tag = Self.selectionMarkTag
            contentView.addSubview(view)
            return view
        }()
        mark.isHidden = !isSelecting
        if !isGrid, let row = self as? SharedSelectableRow {
            let inset = isSelecting ? Self.sharedSelectionRowInset : 0
            if row.selectionLeadingConstraints.first?.constraint
                .constant != (row.selectionLeadingConstraints.first?.base ?? 0) + inset
            {
                row.setSelectionInset(inset)
                if window != nil {
                    UIView.animate(withDuration: 0.25) { self.contentView.layoutIfNeeded() }
                }
            }
        }
        guard isSelecting else { return }
        contentView.bringSubviewToFront(mark)
        let configuration = UIImage.SymbolConfiguration(pointSize: isGrid ? 20 : 22, weight: .regular)
        mark.image = isSelected
            ? UIImage(systemName: "checkmark.circle.fill", withConfiguration: configuration)?
                .applyingSymbolConfiguration(.init(paletteColors: [.white, .tintColor]))
            : UIImage(systemName: "circle", withConfiguration: configuration)?
                .withTintColor(isGrid ? .white : .tertiaryLabel, renderingMode: .alwaysOriginal)
        let side: CGFloat = isGrid ? 22 : 24
        // A tile's check at its top right; a row's at its leading edge, the content moved aside for it.
        mark.frame = isGrid
            ? CGRect(x: contentView.bounds.width - side - 4, y: 4, width: side, height: side)
            : CGRect(x: 12, y: (contentView.bounds.height - side) / 2, width: side, height: side)
        accessibilityTraits = isSelected
            ? accessibilityTraits.union(.selected)
            : accessibilityTraits.subtracting(.selected)
    }
}
