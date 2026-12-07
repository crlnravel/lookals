//
//  BSDTourMapView.swift
//  Lookals
//
//  Created by Carleano Ravelza Wongso on 10/07/26.
//

import CoreLocation
import MapKit
import SwiftUI

struct BSDTourMapView: View {
    @Environment(\.scenePhase) private var scenePhase

    let title: String
    let onBack: () -> Void
    let onLocate: () -> Void
    let onAddMemory: () -> Void

    @State private var viewModel: BSDTourViewModel
    @State private var locationService = BSDTourLocationService()
    @State private var shakeDetector = BSDTourShakeDetector()
    @State private var cameraStep: BSDQuestStep?
    @State private var hasStarted = false

    init(
        title: String = "The Blueprint",
        dependencies: AppDependencies = .preview,
        onBack: @escaping () -> Void = {},
        onLocate: @escaping () -> Void = {},
        onAddMemory: @escaping () -> Void = {}
    ) {
        self._viewModel = State(
            initialValue: BSDTourViewModel(
                persistenceStore: dependencies.bsdTourPersistenceStore,
                identity: dependencies.bsdTourRuntimeContext.identity,
                liveRoomSessionFactory: dependencies.bsdTourRuntimeContext.liveRoomSessionFactory
            )
        )
        self.title = title
        self.onBack = onBack
        self.onLocate = onLocate
        self.onAddMemory = onAddMemory
    }

    var body: some View {
        CustomMapView(
            title: title,
            region: viewModel.mapRegion,
            markers: [],
            coordinateMarkers: coordinateMarkers,
            navigationPolyline: viewModel.navigationPolyline,
            showsUserLocation: true,
            onBack: onBack,
            onLocate: locateTapped
        ) {
            MapCloudOverlay(stage: viewModel.currentCloudStage)
        } bottomOverlay: {
            bottomOverlay
        }
        .sheet(item: $cameraStep) { step in
            CameraCaptureSheet { photoData in
                viewModel.questFlow.updateCapturedPhotoData(photoData, for: step)
                cameraStep = nil
                viewModel.questFlow.advance()
            } onCancel: {
                cameraStep = nil
            }
        }
        .sensoryFeedback(.success, trigger: viewModel.arrivalFeedbackTick)
        .task {
            guard !hasStarted else { return }
            hasStarted = true
            await viewModel.startTour(
                locationService: locationService,
                shakeDetector: shakeDetector,
                sceneIsActive: scenePhase == .active
            )
            locationService.requestAuthorizationAndStart()
        }
        .onChange(of: locationService.authorization, initial: true) { _, newValue in
            viewModel.updateLocationAuthorization(newValue)
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                viewModel.appBecameActive()
                Task { await viewModel.activateLiveRoom() }
            case .inactive, .background:
                Task { await viewModel.deactivateLiveRoom() }
            @unknown default:
                Task { await viewModel.deactivateLiveRoom() }
            }
        }
        .onDisappear {
            Task { await viewModel.liveRoomDisappeared() }
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
    }

    private var coordinateMarkers: [CustomCoordinateMapMarker] {
        var markers: [CustomCoordinateMapMarker] = []

        markers.append(contentsOf: checkpointMarkers)
        markers.append(contentsOf: participantMarkers)

        return markers
    }

    private var checkpointMarkers: [CustomCoordinateMapMarker] {
        viewModel.checkpoints.compactMap { checkpoint in
            guard let style = markerStyle(for: checkpoint) else {
                return nil
            }

            return CustomCoordinateMapMarker(
                id: "checkpoint-\(checkpoint.id)-\(style.accessibilityLabel)",
                style: style,
                coordinate: checkpoint.coordinate
            )
        }
    }

    private var participantMarkers: [CustomCoordinateMapMarker] {
        viewModel.mapParticipants.map { participant in
            CustomCoordinateMapMarker(
                id: "participant-\(participant.id)",
                style: .participantAvatar(
                    imageName: participant.avatarImageName,
                    ringColor: Color.bsdTourRingColor(named: participant.ringColorName),
                    label: participant.name
                ),
                coordinate: participant.coordinate.locationCoordinate
            )
        }
    }

    @ViewBuilder
    private var bottomOverlay: some View {
        ZStack {
            baseControls

            switch viewModel.phase {
            case .unavailable:
                unavailableOverlay

            case .tourCompleted:
                completionOverlay

            case .tourEnded:
                EmptyView()

            default:
                tourOverlay
            }

            debugOverlay
        }
    }

    private var baseControls: some View {
        VStack(spacing: 0) {
            Spacer()

            HStack {
                MapPointsBadge(points: viewModel.questFlow.earnedPoints)

                Spacer()

                MapCameraButton(action: onAddMemory)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, baseControlsBottomPadding)
        }
    }

    private var baseControlsBottomPadding: CGFloat {
        if viewModel.shouldShowQuestWidget, !viewModel.questFlow.isWidgetExpanded {
            return 265
        }

        if viewModel.phase == .tourCompleted, !viewModel.isCompletionExpanded {
            return 145
        }

        return 165
    }

    private var tourOverlay: some View {
        ZStack {
            if shouldShowStatusCard {
                statusCard(bottomPadding: statusCardBottomPadding)
            }

            if viewModel.canShowShakeWidget {
                shakeWidget
            }

            if viewModel.shouldShowQuestWidget {
                BSDTourQuestWidget(
                    flow: viewModel.questFlow,
                    onPhotoRequested: presentCamera
                )
            }
        }
    }

    private var shouldShowStatusCard: Bool {
        viewModel.shouldShowRouteCard ||
        viewModel.phase == .waitingToShake ||
        viewModel.phase == .joinedWaitingRoom ||
        viewModel.shouldShowQuestWidget
    }

    private var statusCardBottomPadding: CGFloat {
        if viewModel.canShowShakeWidget {
            return 132
        }

        if viewModel.shouldShowQuestWidget, !viewModel.questFlow.isWidgetExpanded {
            return 130
        }

        return 32
    }

    private func statusCard(bottomPadding: CGFloat) -> some View {
        VStack(spacing: 0) {
            Spacer()

            BSDTourBottomStatusCard(
                title: statusTitle,
                subtitle: statusSubtitle,
                progress: statusProgress,
                isArrived: !viewModel.shouldShowRouteCard,
                participants: viewModel.joinedParticipantsForDisplay
            )
            .padding(.horizontal, 20)
            .padding(.bottom, bottomPadding)
        }
    }

    private var statusTitle: String {
        if viewModel.shouldShowRouteCard {
            return viewModel.routeCardTitle
        }

        return viewModel.activeDestination?.name ?? "BSD Tour"
    }

    private var statusSubtitle: String {
        if viewModel.shouldShowRouteCard {
            return viewModel.routeCardSubtitle
        }

        return viewModel.arrivedCardSubtitle
    }

    private var statusProgress: Double {
        viewModel.shouldShowRouteCard ? viewModel.routeProgress : 1
    }

    private var shakeWidget: some View {
        ExpandableWidget(
            isExpanded: $viewModel.isShakeWidgetExpanded,
            collapsedMaxWidth: 392,
            expandedMaxWidth: 360,
            horizontalPadding: 20,
            edgePadding: 16
        ) {
            ShakePhoneCollapsedContent(participants: viewModel.joinedParticipantsForDisplay)
        } expandedContent: {
            ShakePhoneQuestContent(participants: viewModel.joinedParticipantsForDisplay)
        }
    }

    private var completionOverlay: some View {
        ExpandableWidget(
            isExpanded: $viewModel.isCompletionExpanded,
            collapsedMaxWidth: 392,
            expandedMaxWidth: 360,
            horizontalPadding: 20,
            edgePadding: 16
        ) {
            BSDTourCompletionCollapsedContent(points: viewModel.questFlow.earnedPoints)
        } expandedContent: {
            BSDTourCompletionExpandedContent(
                points: viewModel.questFlow.earnedPoints,
                participants: viewModel.joinedParticipantsForDisplay,
                onFinish: viewModel.finishTour
            )
        }
    }

    private var unavailableOverlay: some View {
        VStack(spacing: 0) {
            Spacer()

            BSDTourUnavailableCard(onBack: onBack)
                .padding(.horizontal, 20)
                .padding(.bottom, 32)
        }
    }

    @ViewBuilder
    private var debugOverlay: some View {
        #if DEBUG
        VStack(spacing: 0) {
            Spacer()

            HStack {
                BSDTourDebugControls(viewModel: viewModel, shakeDetector: shakeDetector)
                Spacer()
            }
            .padding(.bottom, 24)
        }
        #else
        EmptyView()
        #endif
    }

    private func markerStyle(for checkpoint: BSDTourCheckpoint) -> RadarMarkerStyle? {
        if viewModel.snapshot.revealedCheckpointIDs.contains(checkpoint.id) {
            return .landmark(imageName: checkpoint.landmarkImageName, label: checkpoint.name)
        }

        if viewModel.activeDestination?.id == checkpoint.id,
           viewModel.phase == .navigatingToMeetingPoint || viewModel.phase == .navigatingToCheckpoint {
            return viewModel.phase == .navigatingToMeetingPoint ? .smallDestination : .unknownCheckpoint
        }

        return nil
    }

    private func presentCamera(for step: BSDQuestStep) {
        cameraStep = step
    }

    private func locateTapped() {
        onLocate()
        locationService.requestAuthorizationAndStart()
    }
}

#Preview("BSD Tour Map") {
    BSDTourMapView()
}
