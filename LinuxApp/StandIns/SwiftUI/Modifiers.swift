// Written by hand as a table of signatures: a modifier hands back the view it was given. Nothing is drawn.
import UniformTypeIdentifiers

extension View {
    // MARK: Layout
    nonisolated public func padding(_ i: EdgeInsets) -> some View { self }
    nonisolated public func padding(_ e: Edge.Set = .all, _ l: CGFloat? = nil) -> some View { self }
    nonisolated public func padding(_ l: CGFloat) -> some View { self }
    nonisolated public func frame(width: CGFloat? = nil, height: CGFloat? = nil, alignment: Alignment = .center) -> some View { self }
    nonisolated public func frame(minWidth: CGFloat? = nil, idealWidth: CGFloat? = nil, maxWidth: CGFloat? = nil, minHeight: CGFloat? = nil, idealHeight: CGFloat? = nil, maxHeight: CGFloat? = nil, alignment: Alignment = .center) -> some View { self }
    nonisolated public func containerRelativeFrame(_ a: Axis.Set, alignment: Alignment = .center) -> some View { self }
    nonisolated public func containerRelativeFrame(_ a: Axis.Set, alignment: Alignment = .center, _ length: @escaping (CGFloat, Axis) -> CGFloat) -> some View { self }
    nonisolated public func fixedSize() -> some View { self }
    nonisolated public func fixedSize(horizontal: Bool, vertical: Bool) -> some View { self }
    nonisolated public func layoutPriority(_ v: Double) -> some View { self }
    nonisolated public func offset(_ s: CGSize) -> some View { self }
    nonisolated public func offset(x: CGFloat = 0, y: CGFloat = 0) -> some View { self }
    nonisolated public func position(_ p: CGPoint) -> some View { self }
    nonisolated public func position(x: CGFloat = 0, y: CGFloat = 0) -> some View { self }
    nonisolated public func zIndex(_ v: Double) -> some View { self }
    nonisolated public func aspectRatio(_ r: CGFloat? = nil, contentMode: ContentMode) -> some View { self }
    nonisolated public func aspectRatio(_ r: CGSize, contentMode: ContentMode) -> some View { self }
    nonisolated public func scaledToFit() -> some View { self }
    nonisolated public func scaledToFill() -> some View { self }
    nonisolated public func scaleEffect(_ s: CGFloat, anchor: UnitPoint = .center) -> some View { self }
    nonisolated public func scaleEffect(_ s: CGSize, anchor: UnitPoint = .center) -> some View { self }
    nonisolated public func scaleEffect(x: CGFloat = 1, y: CGFloat = 1, anchor: UnitPoint = .center) -> some View { self }
    nonisolated public func rotationEffect(_ a: Angle, anchor: UnitPoint = .center) -> some View { self }
    nonisolated public func rotation3DEffect(_ a: Angle, axis: (x: CGFloat, y: CGFloat, z: CGFloat), anchor: UnitPoint = .center, anchorZ: CGFloat = 0, perspective: CGFloat = 1) -> some View { self }
    nonisolated public func alignmentGuide(_ g: HorizontalAlignment, computeValue: @escaping (ViewDimensions) -> CGFloat) -> some View { self }
    nonisolated public func alignmentGuide(_ g: VerticalAlignment, computeValue: @escaping (ViewDimensions) -> CGFloat) -> some View { self }
    nonisolated public func ignoresSafeArea(_ r: SafeAreaRegions = .all, edges: Edge.Set = .all) -> some View { self }
    nonisolated public func safeAreaInset<V: View>(edge: VerticalEdge, alignment: HorizontalAlignment = .center, spacing: CGFloat? = nil, @ViewBuilder content: () -> V) -> some View { self }
    nonisolated public func safeAreaInset<V: View>(edge: HorizontalEdge, alignment: VerticalAlignment = .center, spacing: CGFloat? = nil, @ViewBuilder content: () -> V) -> some View { self }
    nonisolated public func safeAreaPadding(_ e: Edge.Set = .all, _ l: CGFloat? = nil) -> some View { self }
    nonisolated public func safeAreaPadding(_ i: EdgeInsets) -> some View { self }
    nonisolated public func gridCellColumns(_ n: Int) -> some View { self }
    nonisolated public func gridCellAnchor(_ a: UnitPoint) -> some View { self }
    nonisolated public func gridCellUnsizedAxes(_ a: Axis.Set) -> some View { self }
    nonisolated public func gridColumnAlignment(_ a: HorizontalAlignment) -> some View { self }
    nonisolated public func layoutValue<K: LayoutValueKey>(key: K.Type, value: K.Value) -> some View { self }
    nonisolated public func coordinateSpace(_ n: NamedCoordinateSpace) -> some View { self }
    nonisolated public func coordinateSpace(name: some Hashable) -> some View { self }
    nonisolated public func geometryGroup() -> some View { self }
    nonisolated public func compositingGroup() -> some View { self }
    nonisolated public func drawingGroup(opaque: Bool = false) -> some View { self }
    // MARK: Drawing
    nonisolated public func background<V: View>(alignment: Alignment = .center, @ViewBuilder content: () -> V) -> some View { self }
    @_disfavoredOverload nonisolated public func background<V: View>(_ v: V, alignment: Alignment = .center) -> some View { self }
    nonisolated public func background<S: ShapeStyle>(_ s: S, ignoresSafeAreaEdges: Edge.Set = .all) -> some View { self }
    nonisolated public func background(ignoresSafeAreaEdges: Edge.Set = .all) -> some View { self }
    nonisolated public func background<S: ShapeStyle, T: Shape>(_ s: S, in: T, fillStyle: FillStyle = FillStyle()) -> some View { self }
    nonisolated public func overlay<V: View>(alignment: Alignment = .center, @ViewBuilder content: () -> V) -> some View { self }
    @_disfavoredOverload nonisolated public func overlay<V: View>(_ v: V, alignment: Alignment = .center) -> some View { self }
    nonisolated public func overlay<S: ShapeStyle>(_ s: S, ignoresSafeAreaEdges: Edge.Set = .all) -> some View { self }
    nonisolated public func overlay<S: ShapeStyle, T: Shape>(_ s: S, in: T, fillStyle: FillStyle = FillStyle()) -> some View { self }
    nonisolated public func containerBackground<S: ShapeStyle>(_ s: S, for: ContainerBackgroundPlacement) -> some View { self }
    nonisolated public func containerBackground<V: View>(for: ContainerBackgroundPlacement, alignment: Alignment = .center, @ViewBuilder content: () -> V) -> some View { self }
    @_disfavoredOverload nonisolated public func foregroundStyle<S: ShapeStyle>(_ s: S) -> some View { self }
    @_disfavoredOverload nonisolated public func foregroundStyle<S: ShapeStyle, T: ShapeStyle>(_ s: S, _ t: T) -> some View { self }
    @_disfavoredOverload nonisolated public func foregroundColor(_ c: Color?) -> some View { self }
    nonisolated public func backgroundStyle<S: ShapeStyle>(_ s: S) -> some View { self }
    nonisolated public func tint(_ c: Color?) -> some View { self }
    nonisolated public func tint<S: ShapeStyle>(_ s: S) -> some View { self }
    @_disfavoredOverload nonisolated public func opacity(_ o: Double) -> some View { self }
    nonisolated public func saturation(_ o: Double) -> some View { self }
    nonisolated public func grayscale(_ o: Double) -> some View { self }
    nonisolated public func brightness(_ o: Double) -> some View { self }
    nonisolated public func contrast(_ o: Double) -> some View { self }
    nonisolated public func blur(radius: CGFloat, opaque: Bool = false) -> some View { self }
    nonisolated public func shadow(color: Color = .black, radius: CGFloat, x: CGFloat = 0, y: CGFloat = 0) -> some View { self }
    nonisolated public func blendMode(_ m: BlendMode) -> some View { self }
    nonisolated public func clipped(antialiased: Bool = false) -> some View { self }
    nonisolated public func clipShape<S: Shape>(_ s: S, style: FillStyle = FillStyle()) -> some View { self }
    nonisolated public func cornerRadius(_ r: CGFloat, antialiased: Bool = true) -> some View { self }
    nonisolated public func mask<V: View>(_ m: V) -> some View { self }
    nonisolated public static func _printChanges() {}
    nonisolated public func mask<V: View>(alignment: Alignment = .center, @ViewBuilder _ m: () -> V) -> some View { self }
    nonisolated public func border<S: ShapeStyle>(_ s: S, width: CGFloat = 1) -> some View { self }
    nonisolated public func hidden() -> some View { self }
    nonisolated public func redacted(reason: RedactionReasons) -> some View { self }
    nonisolated public func unredacted() -> some View { self }
    nonisolated public func privacySensitive(_ b: Bool = true) -> some View { self }
    nonisolated public func invalidatableContent(_ b: Bool = true) -> some View { self }
    nonisolated public func visualEffect(_ e: @escaping @Sendable (EmptyVisualEffect, GeometryProxy) -> some VisualEffect) -> some View { self }
    nonisolated public func contentShape<S: Shape>(_ s: S, eoFill: Bool = false) -> some View { self }
    nonisolated public func contentShape<S: Shape>(_ k: ContentShapeKinds, _ s: S, eoFill: Bool = false) -> some View { self }
    nonisolated public func colorScheme(_ c: ColorScheme) -> some View { self }
    nonisolated public func preferredColorScheme(_ c: ColorScheme?) -> some View { self }
    // MARK: Text
    @_disfavoredOverload nonisolated public func font(_ f: Font?) -> some View { self }
    @_disfavoredOverload nonisolated public func fontWeight(_ w: Font.Weight?) -> some View { self }
    @_disfavoredOverload nonisolated public func fontDesign(_ d: Font.Design?) -> some View { self }
    nonisolated public func fontWidth(_ d: Font.Width?) -> some View { self }
    @_disfavoredOverload nonisolated public func bold(_ b: Bool = true) -> some View { self }
    @_disfavoredOverload nonisolated public func italic(_ b: Bool = true) -> some View { self }
    @_disfavoredOverload nonisolated public func monospaced(_ b: Bool = true) -> some View { self }
    @_disfavoredOverload nonisolated public func monospacedDigit() -> some View { self }
    @_disfavoredOverload nonisolated public func underline(_ b: Bool = true, pattern: Text.LineStyle.Pattern = .solid, color: Color? = nil) -> some View { self }
    @_disfavoredOverload nonisolated public func strikethrough(_ b: Bool = true, pattern: Text.LineStyle.Pattern = .solid, color: Color? = nil) -> some View { self }
    @_disfavoredOverload nonisolated public func kerning(_ k: CGFloat) -> some View { self }
    @_disfavoredOverload nonisolated public func tracking(_ k: CGFloat) -> some View { self }
    @_disfavoredOverload nonisolated public func baselineOffset(_ k: CGFloat) -> some View { self }
    nonisolated public func textCase(_ c: Text.Case?) -> some View { self }
    nonisolated public func lineLimit(_ n: Int?) -> some View { self }
    nonisolated public func lineLimit(_ n: ClosedRange<Int>) -> some View { self }
    nonisolated public func lineLimit(_ n: PartialRangeFrom<Int>) -> some View { self }
    nonisolated public func lineLimit(_ n: PartialRangeThrough<Int>) -> some View { self }
    nonisolated public func lineLimit(_ n: Int, reservesSpace: Bool) -> some View { self }
    nonisolated public func lineSpacing(_ s: CGFloat) -> some View { self }
    nonisolated public func multilineTextAlignment(_ a: TextAlignment) -> some View { self }
    nonisolated public func truncationMode(_ m: Text.TruncationMode) -> some View { self }
    nonisolated public func minimumScaleFactor(_ f: CGFloat) -> some View { self }
    nonisolated public func allowsTightening(_ b: Bool) -> some View { self }
    nonisolated public func textSelection<S: TextSelectability_>(_ s: S) -> some View { self }
    nonisolated public func dynamicTypeSize(_ s: DynamicTypeSize) -> some View { self }
    nonisolated public func dynamicTypeSize<R: RangeExpression>(_ r: R) -> some View where R.Bound == DynamicTypeSize { self }
    nonisolated public func imageScale(_ s: Image.Scale) -> some View { self }
    nonisolated public func symbolRenderingMode(_ m: SymbolRenderingMode?) -> some View { self }
    nonisolated public func symbolVariant(_ m: SymbolVariants) -> some View { self }
    nonisolated public func symbolEffect<E: SymbolEffect>(_ e: E, options: SymbolEffectOptions = .default, isActive: Bool = true) -> some View { self }
    nonisolated public func symbolEffect<E: SymbolEffect, U: Equatable>(_ e: E, options: SymbolEffectOptions = .default, value: U) -> some View { self }
    nonisolated public func symbolEffectsRemoved(_ b: Bool = true) -> some View { self }
    nonisolated public func textFieldStyle<S: TextFieldStyle>(_ s: S) -> some View { self }
    @_disfavoredOverload nonisolated public func textScale(_ s: Text.Scale, isEnabled: Bool = true) -> some View { self }
    nonisolated public func typesettingLanguage(_ l: Locale.Language, isEnabled: Bool = true) -> some View { self }
    // MARK: Controls
    nonisolated public func buttonStyle<S: PrimitiveButtonStyle>(_ s: S) -> some View { self }
    nonisolated public func buttonStyle<S: ButtonStyle>(_ s: S) -> some View { self }
    nonisolated public func buttonBorderShape(_ s: ButtonBorderShape) -> some View { self }
    nonisolated public func buttonRepeatBehavior(_ s: ButtonRepeatBehavior) -> some View { self }
    nonisolated public func controlSize(_ s: ControlSize) -> some View { self }
    nonisolated public func labelStyle<S: LabelStyle>(_ s: S) -> some View { self }
    nonisolated public func labelsHidden() -> some View { self }
    nonisolated public func labelIconToTitleSpacing(_ s: CGFloat) -> some View { self }
    nonisolated public func toggleStyle<S: ToggleStyle>(_ s: S) -> some View { self }
    nonisolated public func pickerStyle<S: PickerStyle>(_ s: S) -> some View { self }
    nonisolated public func progressViewStyle<S: ProgressViewStyle>(_ s: S) -> some View { self }
    nonisolated public func menuStyle<S: MenuStyle>(_ s: S) -> some View { self }
    nonisolated public func menuOrder(_ o: MenuOrder) -> some View { self }
    nonisolated public func menuIndicator(_ v: Visibility) -> some View { self }
    nonisolated public func menuActionDismissBehavior(_ b: MenuActionDismissBehavior) -> some View { self }
    nonisolated public func formStyle<S: FormStyle>(_ s: S) -> some View { self }
    nonisolated public func datePickerStyle<S: DatePickerStyle>(_ s: S) -> some View { self }
    nonisolated public func disabled(_ b: Bool) -> some View { self }
    nonisolated public func submitLabel(_ l: SubmitLabel) -> some View { self }
    nonisolated public func onSubmit(of: SubmitTriggers = .text, _ a: @escaping () -> Void) -> some View { self }
    nonisolated public func autocorrectionDisabled(_ b: Bool = true) -> some View { self }
    nonisolated public func textInputAutocapitalization(_ a: TextInputAutocapitalization?) -> some View { self }
    nonisolated public func focused<V: Hashable>(_ b: FocusState<V>.Binding, equals: V) -> some View { self }
    nonisolated public func focused(_ b: FocusState<Bool>.Binding) -> some View { self }
    nonisolated public func focusable(_ b: Bool = true) -> some View { self }
    nonisolated public func defaultFocus<V: Hashable>(_ b: FocusState<V>.Binding, _ v: V) -> some View { self }
    nonisolated public func keyboardShortcut(_ k: KeyEquivalent, modifiers: EventModifiers = .command) -> some View { self }
    nonisolated public func keyboardShortcut(_ k: KeyboardShortcut?) -> some View { self }
    nonisolated public func onKeyPress(_ k: KeyEquivalent, action: @escaping () -> KeyPress.Result) -> some View { self }
    nonisolated public func onKeyPress(keys: Set<KeyEquivalent>, action: @escaping (KeyPress) -> KeyPress.Result) -> some View { self }
    nonisolated public func badge(_ n: Int) -> some View { self }
    nonisolated public func badge(_ t: Text?) -> some View { self }
    nonisolated public func help(_ k: LocalizedStringKey) -> some View { self }
    nonisolated public func tag<V: Hashable>(_ v: V, includeOptional: Bool = true) -> some View { self }
    nonisolated public func id<I: Hashable>(_ i: I) -> some View { self }
    // MARK: Lists and scrolling
    nonisolated public func listStyle<S: ListStyle>(_ s: S) -> some View { self }
    nonisolated public func listRowBackground<V: View>(_ v: V?) -> some View { self }
    nonisolated public func listRowInsets(_ i: EdgeInsets?) -> some View { self }
    nonisolated public func listRowInsets(_ e: Edge.Set = .all, _ l: CGFloat?) -> some View { self }
    nonisolated public func listRowSeparator(_ v: Visibility, edges: VerticalEdge.Set = .all) -> some View { self }
    nonisolated public func listRowSeparatorTint(_ c: Color?, edges: VerticalEdge.Set = .all) -> some View { self }
    nonisolated public func listRowSpacing(_ s: CGFloat?) -> some View { self }
    nonisolated public func listSectionSpacing(_ s: CGFloat) -> some View { self }
    nonisolated public func listSectionSpacing(_ s: ListSectionSpacing) -> some View { self }
    nonisolated public func listSectionSeparator(_ v: Visibility, edges: VerticalEdge.Set = .all) -> some View { self }
    nonisolated public func listItemTint(_ c: Color?) -> some View { self }
    nonisolated public func headerProminence(_ p: Prominence) -> some View { self }
    nonisolated public func swipeActions<T: View>(edge: HorizontalEdge = .trailing, allowsFullSwipe: Bool = true, @ViewBuilder content: () -> T) -> some View { self }
    nonisolated public func refreshable(@_inheritActorContext action: @escaping @Sendable () async -> Void) -> some View { self }
    nonisolated public func deleteDisabled(_ b: Bool) -> some View { self }
    nonisolated public func moveDisabled(_ b: Bool) -> some View { self }
    nonisolated public func scrollContentBackground(_ v: Visibility) -> some View { self }
    nonisolated public func scrollDisabled(_ b: Bool) -> some View { self }
    nonisolated public func scrollIndicators(_ v: ScrollIndicatorVisibility, axes: Axis.Set = [.vertical, .horizontal]) -> some View { self }
    nonisolated public func scrollClipDisabled(_ b: Bool = true) -> some View { self }
    nonisolated public func scrollBounceBehavior(_ b: ScrollBounceBehavior, axes: Axis.Set = [.vertical]) -> some View { self }
    nonisolated public func scrollDismissesKeyboard(_ m: ScrollDismissesKeyboardMode) -> some View { self }
    nonisolated public func scrollTargetLayout(isEnabled: Bool = true) -> some View { self }
    nonisolated public func scrollTargetBehavior(_ b: some ScrollTargetBehavior) -> some View { self }
    nonisolated public func scrollPosition(id: Binding<(some Hashable)?>, anchor: UnitPoint? = nil) -> some View { self }
    nonisolated public func scrollPosition(_ p: Binding<ScrollPosition>, anchor: UnitPoint? = nil) -> some View { self }
    nonisolated public func scrollTransition<V: VisualEffect>(_ c: ScrollTransitionConfiguration = .interactive, axis: Axis? = nil, transition: @escaping @Sendable (EmptyVisualEffect, ScrollTransitionPhase) -> V) -> some View { self }
    nonisolated public func scrollEdgeEffectStyle(_ s: ScrollEdgeEffectStyle?, for: Edge.Set) -> some View { self }
    nonisolated public func scrollEdgeEffectHidden(_ b: Bool = true, for: Edge.Set = .all) -> some View { self }
    nonisolated public func defaultScrollAnchor(_ a: UnitPoint?) -> some View { self }
    nonisolated public func defaultScrollAnchor(_ a: UnitPoint?, for: ScrollAnchorRole) -> some View { self }
    nonisolated public func contentMargins(_ e: Edge.Set = .all, _ l: CGFloat?, for: ContentMarginPlacement = .automatic) -> some View { self }
    nonisolated public func contentMargins(_ e: Edge.Set = .all, _ i: EdgeInsets, for: ContentMarginPlacement = .automatic) -> some View { self }
    nonisolated public func contentMargins(_ l: CGFloat, for: ContentMarginPlacement = .automatic) -> some View { self }
    nonisolated public func onScrollGeometryChange<T: Equatable>(for: T.Type, of: @escaping (ScrollGeometry) -> T, action: @escaping (T, T) -> Void) -> some View { self }
    nonisolated public func onScrollVisibilityChange(threshold: Double = 0.5, _ a: @escaping (Bool) -> Void) -> some View { self }
    nonisolated public func onScrollTargetVisibilityChange<I: Hashable>(idType: I.Type, threshold: Double = 0.5, _ a: @escaping ([I]) -> Void) -> some View { self }
    nonisolated public func onScrollPhaseChange(_ a: @escaping (ScrollPhase, ScrollPhase) -> Void) -> some View { self }
    nonisolated public func onScrollPhaseChange(_ a: @escaping (ScrollPhase, ScrollPhase, ScrollPhaseChangeContext) -> Void) -> some View { self }
    // MARK: Navigation and presentation
    nonisolated public func navigationTitle(_ k: LocalizedStringKey) -> some View { self }
    nonisolated public func navigationTitle(_ t: Text) -> some View { self }
    @_disfavoredOverload nonisolated public func navigationTitle<S: StringProtocol>(_ s: S) -> some View { self }
    nonisolated public func navigationTitle(_ b: Binding<String>) -> some View { self }
    nonisolated public func navigationSubtitle(_ t: Text) -> some View { self }
    @_disfavoredOverload nonisolated public func navigationSubtitle<S: StringProtocol>(_ s: S) -> some View { self }
    nonisolated public func navigationBarTitleDisplayMode(_ m: NavigationBarItem.TitleDisplayMode) -> some View { self }
    nonisolated public func navigationBarBackButtonHidden(_ b: Bool = true) -> some View { self }
    nonisolated public func navigationBarHidden(_ b: Bool) -> some View { self }
    nonisolated public func navigationDestination<D: Hashable, C: View>(for: D.Type, @ViewBuilder destination: @escaping (D) -> C) -> some View { self }
    nonisolated public func navigationDestination<C: View>(isPresented: Binding<Bool>, @ViewBuilder destination: () -> C) -> some View { self }
    nonisolated public func navigationDestination<D: Hashable, C: View>(item: Binding<D?>, @ViewBuilder destination: @escaping (D) -> C) -> some View { self }
    nonisolated public func toolbar<C: ToolbarContent>(@ToolbarContentBuilder content: () -> C) -> some View { self }
    @_disfavoredOverload nonisolated public func toolbar<C: View>(@ViewBuilder content: () -> C) -> some View { self }
    nonisolated public func toolbar(_ v: Visibility, for: ToolbarPlacement...) -> some View { self }
    nonisolated public func toolbar(removing: ToolbarDefaultItemKind?) -> some View { self }
    nonisolated public func toolbarVisibility(_ v: Visibility, for: ToolbarPlacement...) -> some View { self }
    nonisolated public func toolbarBackground<S: ShapeStyle>(_ s: S, for: ToolbarPlacement...) -> some View { self }
    nonisolated public func toolbarBackground(_ v: Visibility, for: ToolbarPlacement...) -> some View { self }
    nonisolated public func toolbarBackgroundVisibility(_ v: Visibility, for: ToolbarPlacement...) -> some View { self }
    nonisolated public func toolbarColorScheme(_ c: ColorScheme?, for: ToolbarPlacement...) -> some View { self }
    nonisolated public func toolbarTitleDisplayMode(_ m: ToolbarTitleDisplayMode) -> some View { self }
    nonisolated public func toolbarTitleMenu<C: View>(@ViewBuilder content: () -> C) -> some View { self }
    nonisolated public func tabItem<V: View>(@ViewBuilder _ l: () -> V) -> some View { self }
    nonisolated public func tabViewStyle<S: TabViewStyle>(_ s: S) -> some View { self }
    nonisolated public func tabBarMinimizeBehavior(_ b: TabBarMinimizeBehavior) -> some View { self }
    nonisolated public func tabViewBottomAccessory<C: View>(@ViewBuilder content: () -> C) -> some View { self }
    nonisolated public func sheet<C: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> C) -> some View { self }
    nonisolated public func sheet<I: Identifiable, C: View>(item: Binding<I?>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping (I) -> C) -> some View { self }
    nonisolated public func fullScreenCover<C: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> C) -> some View { self }
    nonisolated public func fullScreenCover<I: Identifiable, C: View>(item: Binding<I?>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping (I) -> C) -> some View { self }
    nonisolated public func popover<C: View>(isPresented: Binding<Bool>, attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds), arrowEdge: Edge = .top, @ViewBuilder content: @escaping () -> C) -> some View { self }
    nonisolated public func popover<I: Identifiable, C: View>(item: Binding<I?>, attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds), arrowEdge: Edge = .top, @ViewBuilder content: @escaping (I) -> C) -> some View { self }
    nonisolated public func presentationDetents(_ d: Set<PresentationDetent>) -> some View { self }
    nonisolated public func presentationDetents(_ d: Set<PresentationDetent>, selection: Binding<PresentationDetent>) -> some View { self }
    nonisolated public func presentationDragIndicator(_ v: Visibility) -> some View { self }
    nonisolated public func presentationBackground<S: ShapeStyle>(_ s: S) -> some View { self }
    nonisolated public func presentationBackground<V: View>(alignment: Alignment = .center, @ViewBuilder content: () -> V) -> some View { self }
    nonisolated public func presentationBackgroundInteraction(_ i: PresentationBackgroundInteraction) -> some View { self }
    nonisolated public func presentationCornerRadius(_ r: CGFloat?) -> some View { self }
    nonisolated public func presentationContentInteraction(_ i: PresentationContentInteraction) -> some View { self }
    nonisolated public func presentationCompactAdaptation(_ a: PresentationAdaptation) -> some View { self }
    nonisolated public func presentationSizing(_ a: PresentationSizingStandIn) -> some View { self }
    nonisolated public func interactiveDismissDisabled(_ b: Bool = true) -> some View { self }
    nonisolated public func alert<A: View>(_ k: LocalizedStringKey, isPresented: Binding<Bool>, @ViewBuilder actions: () -> A) -> some View { self }
    nonisolated public func alert<A: View>(_ k: Text, isPresented: Binding<Bool>, @ViewBuilder actions: () -> A) -> some View { self }
    @_disfavoredOverload nonisolated public func alert<S: StringProtocol, A: View>(_ k: S, isPresented: Binding<Bool>, @ViewBuilder actions: () -> A) -> some View { self }
    nonisolated public func alert<A: View, M: View>(_ k: LocalizedStringKey, isPresented: Binding<Bool>, @ViewBuilder actions: () -> A, @ViewBuilder message: () -> M) -> some View { self }
    nonisolated public func alert<A: View, M: View>(_ k: Text, isPresented: Binding<Bool>, @ViewBuilder actions: () -> A, @ViewBuilder message: () -> M) -> some View { self }
    @_disfavoredOverload nonisolated public func alert<S: StringProtocol, A: View, M: View>(_ k: S, isPresented: Binding<Bool>, @ViewBuilder actions: () -> A, @ViewBuilder message: () -> M) -> some View { self }
    nonisolated public func alert<A: View, M: View, T>(_ k: LocalizedStringKey, isPresented: Binding<Bool>, presenting: T?, @ViewBuilder actions: (T) -> A, @ViewBuilder message: (T) -> M) -> some View { self }
    @_disfavoredOverload nonisolated public func alert<S: StringProtocol, A: View, M: View, T>(_ k: S, isPresented: Binding<Bool>, presenting: T?, @ViewBuilder actions: (T) -> A, @ViewBuilder message: (T) -> M) -> some View { self }
    nonisolated public func alert<A: View, T>(_ k: LocalizedStringKey, isPresented: Binding<Bool>, presenting: T?, @ViewBuilder actions: (T) -> A) -> some View { self }
    @_disfavoredOverload nonisolated public func alert<S: StringProtocol, A: View, T>(_ k: S, isPresented: Binding<Bool>, presenting: T?, @ViewBuilder actions: (T) -> A) -> some View { self }
    nonisolated public func confirmationDialog<A: View>(_ k: LocalizedStringKey, isPresented: Binding<Bool>, titleVisibility: Visibility = .automatic, @ViewBuilder actions: () -> A) -> some View { self }
    @_disfavoredOverload nonisolated public func confirmationDialog<S: StringProtocol, A: View>(_ k: S, isPresented: Binding<Bool>, titleVisibility: Visibility = .automatic, @ViewBuilder actions: () -> A) -> some View { self }
    nonisolated public func confirmationDialog<A: View, M: View>(_ k: LocalizedStringKey, isPresented: Binding<Bool>, titleVisibility: Visibility = .automatic, @ViewBuilder actions: () -> A, @ViewBuilder message: () -> M) -> some View { self }
    @_disfavoredOverload nonisolated public func confirmationDialog<S: StringProtocol, A: View, M: View>(_ k: S, isPresented: Binding<Bool>, titleVisibility: Visibility = .automatic, @ViewBuilder actions: () -> A, @ViewBuilder message: () -> M) -> some View { self }
    nonisolated public func confirmationDialog<A: View, M: View, T>(_ k: LocalizedStringKey, isPresented: Binding<Bool>, titleVisibility: Visibility = .automatic, presenting: T?, @ViewBuilder actions: (T) -> A, @ViewBuilder message: (T) -> M) -> some View { self }
    @_disfavoredOverload nonisolated public func confirmationDialog<S: StringProtocol, A: View, M: View, T>(_ k: S, isPresented: Binding<Bool>, titleVisibility: Visibility = .automatic, presenting: T?, @ViewBuilder actions: (T) -> A, @ViewBuilder message: (T) -> M) -> some View { self }
    nonisolated public func confirmationDialog<A: View, T>(_ k: LocalizedStringKey, isPresented: Binding<Bool>, titleVisibility: Visibility = .automatic, presenting: T?, @ViewBuilder actions: (T) -> A) -> some View { self }
    @_disfavoredOverload nonisolated public func confirmationDialog<S: StringProtocol, A: View, T>(_ k: S, isPresented: Binding<Bool>, titleVisibility: Visibility = .automatic, presenting: T?, @ViewBuilder actions: (T) -> A) -> some View { self }
    nonisolated public func contextMenu<M: View>(@ViewBuilder menuItems: () -> M) -> some View { self }
    nonisolated public func contextMenu<M: View, P: View>(@ViewBuilder menuItems: () -> M, @ViewBuilder preview: () -> P) -> some View { self }
    nonisolated public func searchable(text: Binding<String>, placement: SearchFieldPlacement = .automatic, prompt: LocalizedStringKey) -> some View { self }
    nonisolated public func searchable(text: Binding<String>, placement: SearchFieldPlacement = .automatic, prompt: Text? = nil) -> some View { self }
    @_disfavoredOverload nonisolated public func searchable<S: StringProtocol>(text: Binding<String>, placement: SearchFieldPlacement = .automatic, prompt: S) -> some View { self }
    nonisolated public func searchable(text: Binding<String>, isPresented: Binding<Bool>, placement: SearchFieldPlacement = .automatic, prompt: LocalizedStringKey) -> some View { self }
    nonisolated public func searchFocused(_ b: FocusState<Bool>.Binding) -> some View { self }
    // MARK: State and environment
    nonisolated public func environment<V>(_ k: WritableKeyPath<EnvironmentValues, V>, _ v: V) -> some View { self }
    nonisolated public func environment<T: AnyObject & Observable>(_ o: T?) -> some View { self }
    nonisolated public func environmentObject<T: ObservableObject>(_ o: T) -> some View { self }
    nonisolated public func transformEnvironment<V>(_ k: WritableKeyPath<EnvironmentValues, V>, transform: @escaping (inout V) -> Void) -> some View { self }
    nonisolated public func preference<K: PreferenceKey>(key: K.Type, value: K.Value) -> some View { self }
    nonisolated public func transformPreference<K: PreferenceKey>(_ k: K.Type, _ c: @escaping (inout K.Value) -> Void) -> some View { self }
    nonisolated public func onPreferenceChange<K: PreferenceKey>(_ k: K.Type, perform: @escaping @Sendable (K.Value) -> Void) -> some View where K.Value: Equatable { self }
    nonisolated public func overlayPreferenceValue<K: PreferenceKey, V: View>(_ k: K.Type, alignment: Alignment = .center, @ViewBuilder _ t: @escaping (K.Value) -> V) -> some View { self }
    nonisolated public func backgroundPreferenceValue<K: PreferenceKey, V: View>(_ k: K.Type, alignment: Alignment = .center, @ViewBuilder _ t: @escaping (K.Value) -> V) -> some View { self }
    nonisolated public func onChange<V: Equatable>(of: V, initial: Bool = false, _ a: @escaping (V, V) -> Void) -> some View { self }
    nonisolated public func onChange<V: Equatable>(of: V, initial: Bool = false, _ a: @escaping () -> Void) -> some View { self }
    nonisolated public func onAppear(perform: (() -> Void)? = nil) -> some View { self }
    nonisolated public func onDisappear(perform: (() -> Void)? = nil) -> some View { self }
    nonisolated public func onReceive<P: Publisher>(_ p: P, perform: @escaping (P.Output) -> Void) -> some View where P.Failure == Never { self }
    nonisolated public func onOpenURL(perform: @escaping (URL) -> Void) -> some View { self }
    nonisolated public func onContinueUserActivity(_ t: String, perform: @escaping (NSUserActivity) -> Void) -> some View { self }
    @preconcurrency nonisolated public func task(priority: TaskPriority = .userInitiated, @_inheritActorContext _ a: sending @escaping @isolated(any) () async -> Void) -> some View { self }
    @preconcurrency nonisolated public func task<T: Equatable>(id: T, priority: TaskPriority = .userInitiated, @_inheritActorContext _ a: sending @escaping @isolated(any) () async -> Void) -> some View { self }
    nonisolated public func onGeometryChange<T: Equatable & Sendable>(for: T.Type, of: @escaping @Sendable (GeometryProxy) -> T, action: @escaping (T) -> Void) -> some View { self }
    nonisolated public func onGeometryChange<T: Equatable & Sendable>(for: T.Type, of: @escaping @Sendable (GeometryProxy) -> T, action: @escaping (T, T) -> Void) -> some View { self }
    nonisolated public func fileImporter(isPresented: Binding<Bool>, allowedContentTypes: [UTType], onCompletion: @escaping (Result<URL, Error>) -> Void) -> some View { self }
    nonisolated public func fileImporter(isPresented: Binding<Bool>, allowedContentTypes: [UTType], allowsMultipleSelection: Bool, onCompletion: @escaping (Result<[URL], Error>) -> Void) -> some View { self }
    nonisolated public func fileImporter(isPresented: Binding<Bool>, allowedContentTypes: [UTType], allowsMultipleSelection: Bool, onCompletion: @escaping (Result<[URL], Error>) -> Void, onCancellation: @escaping () -> Void) -> some View { self }
    nonisolated public func fileMover(isPresented: Binding<Bool>, file: URL?, onCompletion: @escaping (Result<URL, Error>) -> Void) -> some View { self }
    nonisolated public func quickLookPreview(_ u: Binding<URL?>) -> some View { self }
    // MARK: Motion
    nonisolated public func animation<V: Equatable>(_ a: Animation?, value: V) -> some View { self }
    nonisolated public func animation(_ a: Animation?) -> some View { self }
    nonisolated public func animation<V: View>(_ a: Animation?, @ViewBuilder body: (PlaceholderContentView<Self>) -> V) -> some View { self }
    nonisolated public func transition(_ t: AnyTransition) -> some View { self }
    nonisolated public func contentTransition(_ t: ContentTransition) -> some View { self }
    nonisolated public func transaction(_ t: @escaping (inout Transaction) -> Void) -> some View { self }
    nonisolated public func transaction(value: some Equatable, _ t: @escaping (inout Transaction) -> Void) -> some View { self }
    nonisolated public func matchedGeometryEffect<I: Hashable>(id: I, in: Namespace.ID, properties: MatchedGeometryProperties = .frame, anchor: UnitPoint = .center, isSource: Bool = true) -> some View { self }
    nonisolated public func matchedTransitionSource(id: some Hashable, in: Namespace.ID) -> some View { self }
    nonisolated public func navigationTransition(_ t: NavigationTransitionStandIn) -> some View { self }
    nonisolated public func phaseAnimator<P: Equatable>(_ p: some Sequence<P>, @ViewBuilder content: @escaping (PlaceholderContentView<Self>, P) -> some View, animation: @escaping (P) -> Animation? = { _ in .default }) -> some View { self }
    nonisolated public func phaseAnimator<P: Equatable>(_ p: some Sequence<P>, trigger: some Equatable, @ViewBuilder content: @escaping (PlaceholderContentView<Self>, P) -> some View, animation: @escaping (P) -> Animation? = { _ in .default }) -> some View { self }
    nonisolated public func sensoryFeedback<T: Equatable>(_ f: SensoryFeedback, trigger: T) -> some View { self }
    nonisolated public func sensoryFeedback<T: Equatable>(_ f: SensoryFeedback, trigger: T, condition: @escaping (T, T) -> Bool) -> some View { self }
    nonisolated public func sensoryFeedback<T: Equatable>(trigger: T, _ f: @escaping (T, T) -> SensoryFeedback?) -> some View { self }
    nonisolated public func glassEffect(_ g: Glass = .regular, in: some Shape = Capsule()) -> some View { self }
    nonisolated public func glassEffectID(_ i: (some Hashable & Sendable)?, in: Namespace.ID) -> some View { self }
    // MARK: Gestures
    nonisolated public func onTapGesture(count: Int = 1, perform: @escaping () -> Void) -> some View { self }
    nonisolated public func onTapGesture(count: Int = 1, coordinateSpace: some CoordinateSpaceProtocol = .local, perform: @escaping (CGPoint) -> Void) -> some View { self }
    nonisolated public func onLongPressGesture(minimumDuration: Double = 0.5, maximumDistance: CGFloat = 10, perform: @escaping () -> Void, onPressingChanged: ((Bool) -> Void)? = nil) -> some View { self }
    nonisolated public func gesture<G: Gesture>(_ g: G, including: GestureMask = .all) -> some View { self }
    nonisolated public func gesture<G: Gesture>(_ g: G, isEnabled: Bool) -> some View { self }
    nonisolated public func simultaneousGesture<G: Gesture>(_ g: G, including: GestureMask = .all) -> some View { self }
    nonisolated public func highPriorityGesture<G: Gesture>(_ g: G, including: GestureMask = .all) -> some View { self }
    nonisolated public func allowsHitTesting(_ b: Bool) -> some View { self }
    nonisolated public func defersSystemGestures(on: Edge.Set) -> some View { self }
    nonisolated public func persistentSystemOverlays(_ v: Visibility) -> some View { self }
    nonisolated public func statusBarHidden(_ b: Bool = true) -> some View { self }
    nonisolated public func hoverEffect(_ e: HoverEffect = .automatic) -> some View { self }
    nonisolated public func onHover(perform: @escaping (Bool) -> Void) -> some View { self }
    // MARK: Accessibility
    nonisolated public func accessibilityIdentifier(_ s: String) -> some View { self }
    @_disfavoredOverload nonisolated public func accessibilityLabel(_ k: LocalizedStringKey) -> some View { self }
    @_disfavoredOverload nonisolated public func accessibilityLabel(_ t: Text) -> some View { self }
    @_disfavoredOverload nonisolated public func accessibilityLabel<S: StringProtocol>(_ s: S) -> some View { self }
    @_disfavoredOverload nonisolated public func accessibilityLabel(_ t: Text, isEnabled: Bool) -> some View { self }
    @_disfavoredOverload nonisolated public func accessibilityLabel<V: View>(@ViewBuilder content: (PlaceholderContentView<Self>) -> V) -> some View { self }
    nonisolated public func accessibilityValue(_ k: LocalizedStringKey) -> some View { self }
    nonisolated public func accessibilityValue(_ t: Text) -> some View { self }
    @_disfavoredOverload nonisolated public func accessibilityValue<S: StringProtocol>(_ s: S) -> some View { self }
    nonisolated public func accessibilityHint(_ k: LocalizedStringKey) -> some View { self }
    nonisolated public func accessibilityHint(_ t: Text) -> some View { self }
    @_disfavoredOverload nonisolated public func accessibilityHint<S: StringProtocol>(_ s: S) -> some View { self }
    nonisolated public func accessibilityInputLabels(_ k: [LocalizedStringKey]) -> some View { self }
    nonisolated public func accessibilityInputLabels(_ k: [Text]) -> some View { self }
    @_disfavoredOverload nonisolated public func accessibilityInputLabels<S: StringProtocol>(_ s: [S]) -> some View { self }
    nonisolated public func accessibilityHidden(_ b: Bool) -> some View { self }
    nonisolated public func accessibilityHidden(_ b: Bool, isEnabled: Bool) -> some View { self }
    nonisolated public func accessibilityElement(children: AccessibilityChildBehavior = .ignore) -> some View { self }
    nonisolated public func accessibilityChildren<V: View>(@ViewBuilder children: () -> V) -> some View { self }
    nonisolated public func accessibilityRepresentation<V: View>(@ViewBuilder representation: () -> V) -> some View { self }
    nonisolated public func accessibilityAddTraits(_ t: AccessibilityTraits) -> some View { self }
    nonisolated public func accessibilityRemoveTraits(_ t: AccessibilityTraits) -> some View { self }
    nonisolated public func accessibilitySortPriority(_ p: Double) -> some View { self }
    nonisolated public func accessibilityHeading(_ l: AccessibilityHeadingLevel) -> some View { self }
    nonisolated public func accessibilityTextContentType(_ t: AccessibilityTextContentType) -> some View { self }
    nonisolated public func accessibilityAction(_ k: AccessibilityActionKind = .default, _ h: @escaping () -> Void) -> some View { self }
    nonisolated public func accessibilityAction(named: LocalizedStringKey, _ h: @escaping () -> Void) -> some View { self }
    nonisolated public func accessibilityAction(named: Text, _ h: @escaping () -> Void) -> some View { self }
    @_disfavoredOverload nonisolated public func accessibilityAction<S: StringProtocol>(named: S, _ h: @escaping () -> Void) -> some View { self }
    nonisolated public func accessibilityActions<C: View>(@ViewBuilder _ c: () -> C) -> some View { self }
    nonisolated public func accessibilityAdjustableAction(_ h: @escaping (AccessibilityAdjustmentDirection) -> Void) -> some View { self }
    nonisolated public func accessibilityScrollAction(_ h: @escaping (Edge) -> Void) -> some View { self }
    nonisolated public func accessibilityFocused(_ b: AccessibilityFocusState<Bool>.Binding) -> some View { self }
    nonisolated public func accessibilityFocused<V: Hashable>(_ b: AccessibilityFocusState<V>.Binding, equals: V) -> some View { self }
    nonisolated public func accessibilityShowsLargeContentViewer() -> some View { self }
    nonisolated public func accessibilityShowsLargeContentViewer<V: View>(@ViewBuilder _ c: () -> V) -> some View { self }
    nonisolated public func accessibilityIgnoresInvertColors(_ b: Bool = true) -> some View { self }
    nonisolated public func accessibilityRespondsToUserInteraction(_ b: Bool = true) -> some View { self }
    nonisolated public func accessibilityCustomContent(_ k: Text, _ v: Text) -> some View { self }
    nonisolated public func speechSpellsOutCharacters(_ b: Bool = true) -> some View { self }
    nonisolated public func speechAnnouncementsQueued(_ b: Bool = true) -> some View { self }
    nonisolated public func equatable() -> EquatableView<Self> where Self: Equatable { .init(content: self) }
}
