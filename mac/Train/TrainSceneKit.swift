import AppKit
import SceneKit
import SwiftUI

// SceneKit train controls and artwork adapted from GaoJieZou's travel train.
struct GQWorldItem: Equatable {
    let id: String
    let title: String
    let kind: String
    let level: Int
    let x: Double
    let z: Double
    var movable = true
}

struct GQWorldScene: NSViewRepresentable {
    let mode: String
    let items: [GQWorldItem]
    let selectedID: String?
    let yaw: Double
    let zoom: Double
    var trainTravelling = false
    let onSelect: (String?) -> Void
    let onMove: (String, Double, Double) -> Void
    var onZoom: ((Double) -> Void)? = nil
    var onRotate: ((Double) -> Void)? = nil

    func makeNSView(context: Context) -> GQWorldSCNView {
        let view = GQWorldSCNView(frame: .zero)
        view.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 1)
        view.antialiasingMode = .multisampling4X
        view.preferredFramesPerSecond = 30
        view.rendersContinuously = false
        view.isPlaying = true
        view.allowsCameraControl = false
        view.onSelect = onSelect
        view.onMove = onMove
        view.onZoom = onZoom
        view.onRotate = onRotate
        return view
    }
    func updateNSView(_ view: GQWorldSCNView, context: Context) {
        view.onSelect = onSelect
        view.onMove = onMove
        view.onZoom = onZoom
        view.onRotate = onRotate
        let signature = "\(mode)|" + items.map {
            "\($0.id):\($0.title):\($0.kind):\($0.level):\($0.x):\($0.z)"
        }.joined(separator: "|")
        if view.sceneSignature != signature {
            view.sceneSignature = signature
            view.scene = GQWorldBuilder.scene(mode: mode, items: items, selectedID: nil)
            view.itemNodes = Dictionary(uniqueKeysWithValues: (items.compactMap { item in
                view.scene?.rootNode.childNode(withName: "item:\(item.id)", recursively: true).map { (item.id, $0) }
            }))
            view.selectedID = nil
        }
        view.movableIDs = Set(items.filter(\.movable).map(\.id))
        if mode == "train", view.trainTravelling != trainTravelling || view.motionScene !== view.scene {
            view.trainTravelling = trainTravelling
            view.motionScene = view.scene
            if let root = view.scene?.rootNode { GQWorldBuilder.setTrainMotion(root, active: trainTravelling) }
        }
        view.updateSelection(selectedID)
        for (id,node) in view.itemNodes {
            node.childNode(withName:"world-plaque",recursively:false)?.isHidden = id != selectedID
        }
        if let camera = view.scene?.rootNode.childNode(withName: "camera", recursively: false) {
            let angle = yaw * .pi / 180
            let distance = mode == "train" ? 19.0 : 17.0
            camera.position = SCNVector3(sin(angle) * distance, 13, cos(angle) * distance)
            camera.look(at: SCNVector3(0, 0, 0))
            camera.camera?.orthographicScale = zoom
            view.pointOfView = camera
        }
    }
    static func dismantleNSView(_ view: GQWorldSCNView, coordinator: ()) {
        view.isPlaying = false
        view.scene = nil
    }
}

final class GQWorldSCNView: SCNView {
    private var visibilityObservers:[NSObjectProtocol]=[]
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for observer in visibilityObservers { NotificationCenter.default.removeObserver(observer) };visibilityObservers=[]
        if window != nil {
            for name in [NSView.boundsDidChangeNotification,NSWindow.didMiniaturizeNotification,NSWindow.didDeminiaturizeNotification,NSApplication.didHideNotification,NSApplication.didUnhideNotification] {
                visibilityObservers.append(NotificationCenter.default.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in self?.updateVisibility() })
            }
        }
        updateVisibility()
    }
    override func layout() { super.layout();updateVisibility() }
    private func updateVisibility() { isPlaying = window?.isVisible == true && window?.isMiniaturized != true && !isHiddenOrHasHiddenAncestor && !visibleRect.isEmpty && !NSApp.isHidden }
    deinit { for observer in visibilityObservers { NotificationCenter.default.removeObserver(observer) } }
    var sceneSignature = ""
    var trainTravelling = false
    weak var motionScene: SCNScene?
    var selectedID: String?
    var itemNodes: [String: SCNNode] = [:]
    var movableIDs = Set<String>()
    var onSelect: ((String?) -> Void)?
    var onMove: ((String, Double, Double) -> Void)?
    var onZoom: ((Double) -> Void)?
    var onRotate: ((Double) -> Void)?
    func updateSelection(_ id: String?) {
        guard selectedID != id else { return }
        for node in itemNodes.values { node.childNode(withName: "selection-ring", recursively: false)?.removeFromParentNode() }
        selectedID = id
        guard let id, let node = itemNodes[id] else { return }
        let ring = SCNTorus(ringRadius: sceneSignature.hasPrefix("train") ? 1.08 : 0.95, pipeRadius: 0.04)
        let m = SCNMaterial(); m.diffuse.contents = NSColor.systemYellow; m.lightingModel = .physicallyBased
        ring.materials = [m]
        let marker = SCNNode(geometry: ring); marker.name = "selection-ring"; marker.position.y = 0.08
        node.addChildNode(marker)
    }
    private var mouseStart = NSPoint.zero
    private var draggingID: String?
    private var didDrag = false
    private var dragOrigin: SCNVector3?

    private func itemID(at event: NSEvent) -> String? {
        let point = convert(event.locationInWindow, from: nil)
        for result in hitTest(point, options: [.firstFoundOnly: false]) {
            var node: SCNNode? = result.node
            while let current = node {
                if let name = current.name, name.hasPrefix("item:") { return String(name.dropFirst(5)) }
                node = current.parent
            }
        }
        return nil
    }
    private func groundPoint(at event: NSEvent) -> SCNVector3? {
        let p = convert(event.locationInWindow, from: nil)
        let near = unprojectPoint(SCNVector3(Float(p.x), Float(p.y), 0))
        let far = unprojectPoint(SCNVector3(Float(p.x), Float(p.y), 1))
        let dy = far.y - near.y
        guard abs(dy) > 0.0001 else { return nil }
        let t = -near.y / dy
        return SCNVector3(near.x + (far.x - near.x) * t, 0, near.z + (far.z - near.z) * t)
    }
    override func mouseDown(with event: NSEvent) {
        mouseStart = convert(event.locationInWindow, from: nil)
        draggingID = itemID(at: event)
        didDrag = false
        dragOrigin = draggingID.flatMap { itemNodes[$0]?.position }
        onSelect?(draggingID)
    }
    override func mouseDragged(with event: NSEvent) {
        if draggingID == nil {
            let current = convert(event.locationInWindow, from:nil)
            onRotate?(Double(current.x-mouseStart.x)*0.28)
            mouseStart=current
            return
        }
        guard let id = draggingID, movableIDs.contains(id), let node = itemNodes[id],
              let point = groundPoint(at: event) else { return }
        let current = convert(event.locationInWindow, from: nil)
        if hypot(current.x - mouseStart.x, current.y - mouseStart.y) < 4 && !didDrag { return }
        didDrag = true
        node.position.x = min(7, max(-7, point.x))
        node.position.z = 0
    }
    override func mouseUp(with event: NSEvent) {
        if didDrag, let id = draggingID, let node = itemNodes[id] {
            let proposed=node.position
            // Rejected placements snap back; accepted ones arrive through the saved/draft model.
            if let dragOrigin { node.position=dragOrigin }
            onMove?(id, Double(proposed.x), Double(proposed.z))
        }
        draggingID = nil
        didDrag = false
    }
    override func scrollWheel(with event:NSEvent) {
        if let onZoom { onZoom(Double(event.scrollingDeltaY)*0.06) }
        else { super.scrollWheel(with:event) }
    }
}

enum GQWorldBuilder {
    static func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
        NSColor(calibratedRed: r, green: g, blue: b, alpha: 1)
    }
    static func mat(_ c: NSColor, metal: CGFloat = 0.0, rough: CGFloat = 0.56) -> SCNMaterial {
        let m = SCNMaterial()
        m.diffuse.contents = c
        m.metalness.contents = metal
        m.roughness.contents = rough
        m.lightingModel = .physicallyBased
        return m
    }
    @discardableResult static func box(_ parent: SCNNode, _ w: CGFloat, _ h: CGFloat, _ d: CGFloat,
                                        _ x: Float, _ y: Float, _ z: Float, _ c: NSColor,
                                        chamfer: CGFloat = 0.06, metal: CGFloat = 0) -> SCNNode {
        let g = SCNBox(width: w, height: h, length: d, chamferRadius: chamfer)
        g.materials = [mat(c, metal: metal)]
        let n = SCNNode(geometry: g); n.position = SCNVector3(x,y,z); parent.addChildNode(n); return n
    }
    @discardableResult static func cylinder(_ parent: SCNNode, _ radius: CGFloat, _ h: CGFloat,
                                             _ x: Float, _ y: Float, _ z: Float, _ c: NSColor,
                                             metal: CGFloat = 0) -> SCNNode {
        let g = SCNCylinder(radius: radius, height: h); g.radialSegmentCount = 24
        g.materials = [mat(c, metal: metal)]
        let n = SCNNode(geometry: g); n.position = SCNVector3(x,y,z); parent.addChildNode(n); return n
    }
    @discardableResult static func sphere(_ parent: SCNNode, _ r: CGFloat, _ x: Float, _ y: Float,
                                           _ z: Float, _ c: NSColor, metal: CGFloat = 0) -> SCNNode {
        let g = SCNSphere(radius: r); g.segmentCount = 20; g.materials = [mat(c, metal: metal)]
        let n = SCNNode(geometry: g); n.position = SCNVector3(x,y,z); parent.addChildNode(n); return n
    }
    static func cone(_ parent: SCNNode, _ bottom: CGFloat, _ top: CGFloat, _ h: CGFloat,
                     _ x: Float, _ y: Float, _ z: Float, _ c: NSColor) {
        let g = SCNCone(topRadius: top, bottomRadius: bottom, height: h); g.radialSegmentCount = 8
        g.materials = [mat(c)]
        let n = SCNNode(geometry: g); n.position = SCNVector3(x,y,z); parent.addChildNode(n)
    }
    static func scene(mode: String, items: [GQWorldItem], selectedID: String?) -> SCNScene {
        let scene = SCNScene()
        scene.background.contents = color(0.70, 0.84, 0.92)
        let root = scene.rootNode
        let camera = SCNNode(); camera.name = "camera"; camera.camera = SCNCamera()
        camera.camera?.usesOrthographicProjection = true
        camera.camera?.zNear = 0.1; camera.camera?.zFar = 100
        root.addChildNode(camera)
        let ambient = SCNNode(); ambient.light = SCNLight(); ambient.light?.type = .ambient
        ambient.light?.color = NSColor(calibratedWhite: 0.68, alpha: 1); root.addChildNode(ambient)
        let sun = SCNNode(); sun.light = SCNLight(); sun.light?.type = .directional
        sun.light?.color = NSColor(calibratedWhite: 0.96, alpha: 1)
        sun.light?.castsShadow = true; sun.light?.shadowRadius = 5
        sun.eulerAngles = SCNVector3(-0.9,0.7,-0.35); root.addChildNode(sun)
        premiumLighting(scene,mode:mode)
        let worldStage = items.first(where: { $0.kind == "__world" })?.level ?? 0
        if mode == "interior" {
            if let carriage=items.first(where:{ $0.kind != "__world" }) { trainInteriorGround(root, item:carriage) }
            return scene
        }
        premiumTrainGround(root, stage: worldStage)
        for item in items where item.kind != "__world" {
            let node = SCNNode()
            node.name = "item:\(item.id)"
            node.position = SCNVector3(Float(item.x), 0, Float(item.z))
            root.addChildNode(node)
            premiumTrainCar(node, item)
            if !item.title.isEmpty {
                worldPlaque(node, item: item, mode: mode)
                node.childNode(withName: "world-plaque", recursively: false)?.isHidden = selectedID != item.id
            }
        }
        return scene
    }
    static func legacyTrainCar(_ n: SCNNode, _ item: GQWorldItem) {
        if item.kind == "ghost" {
            let frame = SCNBox(width:2.04,height:1.15,length:1.24,chamferRadius:0.04)
            let blueprint=mat(color(0.22,0.78,0.75),metal:0.15)
            blueprint.fillMode = .lines
            blueprint.lightingModel = .constant
            frame.materials=[blueprint]
            let body=SCNNode(geometry:frame); body.position.y=1.06; n.addChildNode(body)
            for x: Float in [-0.68,0.68] { for z: Float in [-0.5,0.5] {
                let wheel=cylinder(n,0.20,0.07,x,0.28,z,color(0.24,0.55,0.54))
                wheel.eulerAngles.x = .pi/2
            } }
            return
        }
        let level=max(1,item.level)
        let base=item.kind == "engine" ? color(0.16,0.47,0.52) : color(0.76,0.36,0.24)
        let dark=color(0.20,0.27,0.31), gold=color(0.88,0.70,0.40)
        box(n,2.1,0.19,1.35,0,0.55,0,dark,metal:0.45)
        for x: Float in [-0.68,0.68] { for z: Float in [-0.5,0.5] {
            let wheel=cylinder(n,0.23,0.12,x,0.30,z,dark,metal:0.45); wheel.eulerAngles.x = .pi/2
            wheel.runAction(.repeatForever(.rotateBy(x:0,y:CGFloat.pi*2,z:0,duration:3)))
        } }
        box(n,1.85,0.92,1.22,0,1.13,0,base,metal:0.18)
        box(n,2.05,0.16,1.36,0,1.68,0,level >= 3 ? gold : dark,metal:0.26)
        for x: Float in [-0.62,-0.2,0.22,0.64] {
            box(n,0.27,0.31,0.025,x,1.24,-0.625,color(0.48,0.78,0.86),metal:0.12)
            box(n,0.27,0.31,0.025,x,1.24,0.625,color(0.48,0.78,0.86),metal:0.12)
        }
        if item.kind == "engine" {
            cylinder(n,0.23,1.10,-0.55,1.0,0,gold,metal:0.42)
            cylinder(n,0.13,0.60,-0.57,1.80,0,dark,metal:0.52)
            sphere(n,0.20,-1.02,1.08,0,color(1,0.84,0.50))
        } else if level >= 2 {
            for z: Float in [-0.51,0.51] { box(n,1.60,0.06,0.08,0,1.68,z,gold,metal:0.42) }
        }
        if level >= 4 { box(n,0.48,0.32,0.48,0,1.92,0,color(0.51,0.75,0.80),metal:0.20) }
        finishTrain(n,kind:item.kind,level:level)
    }
    static func trainInteriorGround(_ root:SCNNode,item:GQWorldItem) {
        let wood=color(0.66,0.44,0.28), cream=color(0.93,0.84,0.67), teal=color(0.25,0.55,0.57)
        detailBox(root,7.5,0.28,3.0,0,-0.15,0,1)
        box(root,7.5,2.8,0.13,0,1.25,-1.45,cream)
        box(root,0.13,2.8,3.0,-3.7,1.25,0,cream)
        box(root,0.13,2.8,3.0,3.7,1.25,0,cream)
        for x:Float in [-2.35,0,2.35] {
            box(root,1.55,1.20,0.08,x,1.65,-1.36,color(0.44,0.74,0.82),metal:0.12)
            box(root,1.72,0.07,0.15,x,2.3,-1.30,wood)
            for side:Float in [-0.83,0.83] { box(root,0.07,1.25,0.16,x+side,1.65,-1.3,wood) }
        }
        for x:Float in [-2.7,-0.9,0.9,2.7] {
            cylinder(root,0.15,0.10,x,2.55,0,color(0.99,0.87,0.55),metal:0.15)
        }
        switch item.kind {
        case "sleeper":
            for x:Float in [-2.2,0.2,2.4] {
                box(root,1.7,0.28,1.0,x,0.37,0.45,teal)
                box(root,0.55,0.12,0.72,x-0.45,0.59,0.45,cream)
            }
        case "dining":
            for x:Float in [-2.2,0,2.2] {
                box(root,1.35,0.12,0.75,x,0.80,0.05,wood)
                for z:Float in [-0.55,0.55] { box(root,0.62,0.32,0.48,x,0.29,z,teal) }
                cylinder(root,0.18,0.08,x,0.91,0.05,color(0.97,0.91,0.80))
            }
        case "observation":
            for x:Float in [-2.2,0,2.2] {
                box(root,1.35,0.27,0.75,x,0.30,0.3,teal)
                box(root,1.35,0.68,0.18,x,0.75,-0.12,teal)
            }
            cylinder(root,0.17,1.24,0,0.63,1.03,color(0.62,0.68,0.71),metal:0.6)
            sphere(root,0.27,0,1.3,1.03,color(0.37,0.58,0.68),metal:0.3)
        case "garden":
            for x:Float in [-2.4,-0.8,0.8,2.4] {
                cylinder(root,0.32,0.28,x,0.18,0.65,wood)
                sphere(root,0.39,x,0.75,0.65,color(0.28,0.62,0.39))
                sphere(root,0.20,x+0.15,1.0,0.65,color(0.84,0.48,0.52))
            }
        default:
            for x:Float in [-2.3,0,2.3] {
                box(root,1.6,1.35,0.45,x,0.72,0.45,wood)
                for y:Float in [0.40,0.75,1.10] { box(root,1.45,0.07,0.48,x,y,0.48,cream) }
                for offset:Float in [-0.45,0,0.45] { box(root,0.15,0.26,0.22,x+offset,0.95,0.48,teal) }
            }
        }
        box(root,6.9,0.015,0.35,0,0.02,1.1,color(0.49,0.27,0.22),chamfer:0.02)
        for x:Float in [-2.35,0,2.35] {
            for side:Float in [-0.68,0.68] { for j in 0..<3 { cylinder(root,0.028,1.16,x+side+Float(j)*0.035,1.68,-1.23,color(0.55,0.34,0.27)) } }
            box(root,1.52,0.035,0.14,x,1.03,-1.2,color(0.75,0.56,0.31))
            if item.kind == "dining" {
                for z:Float in [-0.22,0.22] { cylinder(root,0.12,0.015,x,0.91,z,.white);cylinder(root,0.034,0.15,x+0.29,0.98,z,color(0.78,0.82,0.74),metal:0.2) }
                cylinder(root,0.06,0.22,x,1.02,0,cream);glow(sphere(root,0.038,x,1.16,0,color(0.96,0.74,0.35)),cream)
            }
            if item.kind == "garden" { foliage(root,index:3,x:x,y:0.22,z:0.3,height:1.0) }
        }
        if item.level>=3 { for x:Float in [-3.4,3.4] { cylinder(root,0.06,2.5,x,1.27,1.24,color(0.87,0.68,0.39),metal:0.28) } }
    }
}
extension GQWorldBuilder {
    private static var premiumImages: [Int:NSImage] = [:]
    static func surface(_ quadrant:Int, tint:NSColor = .white, metal:CGFloat = 0.1) -> SCNMaterial {
        let m=mat(tint,metal:metal,rough:quadrant == 3 ? 0.34 : 0.7)
        if premiumImages[quadrant] == nil,
           let url=Bundle.main.url(forResource:"WorldMaterialsV357",withExtension:"png"),
           let im=GQSharedArt.image(url),let cg=im.cgImage(forProposedRect:nil,context:nil,hints:nil),
           let tile=cg.cropping(to:CGRect(x:cg.width/2*(quadrant%2),y:cg.height/2*(quadrant/2),width:cg.width/2,height:cg.height/2)) {
            premiumImages[quadrant]=NSImage(cgImage:tile,size:NSSize(width:tile.width,height:tile.height))
        }
        if let image=premiumImages[quadrant] { m.diffuse.contents=image;m.multiply.contents=tint }
        return m
    }
    // Runtime atlas sampling removes transparent margins without modifying source art.
    static func opaqueSprite(_ image:NSImage) -> NSImage {
        guard let cg=image.cgImage(forProposedRect:nil,context:nil,hints:nil) else { return image }
        let w=cg.width,h=cg.height
        var pixels=[UInt8](repeating:0,count:w*h*4)
        guard let ctx=CGContext(data:&pixels,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        ctx.draw(cg,in:CGRect(x:0,y:0,width:w,height:h))
        var minX=w,minY=h,maxX=0,maxY=0
        for y in 0..<h { for x in 0..<w where pixels[(y*w+x)*4+3]>32 {
            minX=min(minX,x);maxX=max(maxX,x);minY=min(minY,y);maxY=max(maxY,y)
        } }
        guard maxX>minX,maxY>minY,
              let crop=cg.cropping(to:CGRect(x:max(0,minX-2),y:max(0,minY-2),width:min(w-minX,maxX-minX+5),height:min(h-minY,maxY-minY+5))) else { return image }
        return NSImage(cgImage:crop,size:NSSize(width:crop.width,height:crop.height))
    }
    @discardableResult static func detailBox(_ n:SCNNode,_ w:CGFloat,_ h:CGFloat,_ d:CGFloat,_ x:Float,_ y:Float,_ z:Float,_ texture:Int) -> SCNNode {
        let b=box(n,w,h,d,x,y,z,.white,chamfer:min(0.035,min(w,h,d)/4)); b.geometry?.materials=[(w,h),(d,h),(w,h),(d,h),(w,d),(w,d)].map { u,v in
            let m=surface(texture);m.diffuse.wrapS = .repeat;m.diffuse.wrapT = .repeat
            m.diffuse.contentsTransform=SCNMatrix4MakeScale(max(0.25,u/2),max(0.25,v/2),1);return m
        };return b
    }
    @discardableResult static func ring(_ n:SCNNode,r:CGFloat,pipe:CGFloat,y:Float,tint:NSColor) -> SCNNode {
        let g=SCNTorus(ringRadius:r,pipeRadius:pipe);g.ringSegmentCount=64;g.pipeSegmentCount=10;g.materials=[mat(tint,metal:0.45)]
        let node=SCNNode(geometry:g);node.position.y=CGFloat(y);n.addChildNode(node);return node
    }
    static func glow(_ node:SCNNode,_ tint:NSColor) {
        node.geometry?.firstMaterial?.emission.contents=tint;node.geometry?.firstMaterial?.emission.intensity=0.65
    }
    static func pitchedRoof(_ n:SCNNode,w:Float,d:CGFloat,y:Float,tint:NSColor) {
        for side:Float in [-1,1] {
            let roof=box(n,CGFloat(w)*0.61,0.095,d,side*w*0.25,y,0,tint,chamfer:0.02)
            roof.eulerAngles.z=CGFloat(-side)*0.48
            for i in 0..<8 {
                let rib=box(roof,CGFloat(w)*0.61,0.035,0.035,0,0.057,Float(i-4)*Float(d)/8,tint.blended(withFraction:0.16,of:.white)!,chamfer:0.01)
                rib.castsShadow=false
            }
        }
        cylinder(n,0.065,d,0,y+w*0.13,0,tint).eulerAngles.x = .pi/2
    }
    private static var foliageCache:[Int:NSImage]=[:]
    static func foliage(_ n:SCNNode,index:Int,x:Float,y:Float=0,z:Float,height:CGFloat) {
        if foliageCache[index] == nil,
           let url = Bundle.main.url(forResource: "FoliageV357", withExtension: "png"),
           let atlas = GQSharedArt.image(url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let column = index % 4, row = index / 4
            let left = atlas.width * column / 4, right = atlas.width * (column + 1) / 4
            let top = atlas.height * row / 2, bottom = atlas.height * (row + 1) / 2
            if let tile = atlas.cropping(to: CGRect(x: left, y: top, width: right - left, height: bottom - top)) {
                let sprite = NSImage(cgImage: tile, size: NSSize(width: tile.width, height: tile.height))
                foliageCache[index] = opaqueSprite(sprite)
            }
        }
        guard let image=foliageCache[index] else { return }
        let g=SCNPlane(width:height*image.size.width/image.size.height,height:height)
        let m=mat(.white);m.diffuse.contents=image;m.lightingModel = .constant;m.isDoubleSided=true;g.materials=[m]
        let node=SCNNode(geometry:g);node.position=SCNVector3(CGFloat(x),CGFloat(y)+height/2,CGFloat(z));node.castsShadow=false
        let billboard=SCNBillboardConstraint();billboard.freeAxes = .Y;node.constraints=[billboard];n.addChildNode(node)
    }
    static func premiumTrainGround(_ n:SCNNode,stage:Int) {
        let terrain=stage == 2 ? color(0.80,0.87,0.86) : stage == 1 ? color(0.69,0.63,0.44) : color(0.32,0.49,0.34)
        let meadow=box(n,100,0.12,100,0,-0.48,0,terrain,chamfer:0)
        if stage == 0 { meadow.geometry?.materials=[meadowMaterial("farm")] }
        for layer in (0...2).reversed() {
            landscapeRidge(n,layer:layer,tint:terrain.blended(withFraction:0.20+CGFloat(layer)*0.16,of:color(0.64,0.76,0.75))!)
        }
        for i in 0..<24 {
            let x=Float(i*19%37)-18,z=Float(i*13%5)+3.8
            foliage(n,index:stage == 2 || i%3 == 0 ? 2 : 1,x:x,y:-0.40,z:z,height:2.1+CGFloat(i%4)*0.36)
        }
        detailBox(n,24,0.16,2.05,0,-0.27,0,2)
        for i in -23...23 { detailBox(n,0.15,0.07,1.80,Float(i)*0.5,-0.13,0,1).name="parked-sleeper" }
        for z:Float in [-0.56,0.56] { box(n,24,0.10,0.065,0,-0.06,z,color(0.49,0.52,0.52),chamfer:0.01,metal:0.7) }
        let stationGroup=SCNNode();stationGroup.name="train-station";n.addChildNode(stationGroup)
        let n=stationGroup
        detailBox(n,19,0.28,2.6,0,-0.25,-2.8,2)
        for i in -16...16 { box(n,0.42,0.015,0.13,Float(i)*0.53,-0.09,-1.58,color(0.89,0.78,0.51),chamfer:0.01) }
        for x:Float in [-7,0,7] {
            cylinder(n,0.055,1.65,x,0.71,-3.6,color(0.26,0.30,0.26))
            glow(sphere(n,0.12,x,1.58,-3.6,color(0.96,0.78,0.48)),color(0.96,0.78,0.48))
            detailBox(n,1.10,0.085,0.4,x,0.27,-2.9,1)
            for dx:Float in [-0.4,0.4] { cylinder(n,0.04,0.35,x+dx,0.1,-2.9,color(0.26,0.30,0.26)) }
        }
        let station=SCNNode();station.position=SCNVector3(-6,0,-5.3);n.addChildNode(station)
        detailBox(station,2.8,1.5,1.35,0,0.65,0,1)
        pitchedRoof(station,w:3.4,d:1.7,y:1.65,tint:color(0.27,0.38,0.36))
        box(station,0.48,0.94,0.03,0,0.40,0.69,color(0.17,0.26,0.28))
        for x:Float in [-0.91,0.91] { glow(box(station,0.51,0.56,0.04,x,0.8,0.70,color(0.88,0.70,0.40)),color(0.88,0.70,0.40)) }
    }
    static func premiumTrainCar(_ n:SCNNode,_ item:GQWorldItem) {
        if item.kind == "ghost" { legacyTrainCar(n,item);return }
        let level=max(1,item.level),brass=color(0.80,0.63,0.33),iron=color(0.12,0.18,0.20),ivory=color(0.88,0.81,0.64)
        box(n,2.05,0.15,1.22,0,0.44,0,iron,metal:0.5)
        for x:Float in [-0.66,0,0.66] { for z:Float in [-0.54,0.54] {
            let wheel=SCNNode();wheel.name="train-wheel";wheel.position=SCNVector3(x,0.23,z);n.addChildNode(wheel)
            cylinder(wheel,0.25,0.13,0,0,0,iron,metal:0.55).eulerAngles.x = .pi/2
            cylinder(wheel,0.12,0.015,0,0,z<0 ? -0.076:0.076,brass,metal:0.6).eulerAngles.x = .pi/2
            for j in 0..<6 { let a=Float(j)*Float.pi/3
                beam(wheel,from:SCNVector3(0,0,z<0 ? -0.083:0.083),to:SCNVector3(sin(a)*0.21,cos(a)*0.21,z<0 ? -0.083:0.083),radius:0.012,tint:brass)
            }
        } }
        for x:Float in [-1.10,1.10] { box(n,0.25,0.08,0.16,x,0.41,0,iron,metal:0.65) }
        if item.kind == "engine" {
            let boiler=cylinder(n,0.41,1.27,-0.35,0.98,0,iron,metal:0.4);boiler.eulerAngles.z = .pi/2
            for x:Float in [-0.88,-0.45,-0.05] {
                let band=ring(n,r:0.418,pipe:0.024,y:0.98,tint:brass);band.position.x=CGFloat(x);band.eulerAngles.z = .pi/2
            }
            detailBox(n,0.74,1.06,1.04,0.60,1.04,0,3)
            box(n,0.93,0.14,1.29,0.60,1.63,0,iron,chamfer:0.10)
            for z:Float in [-0.53,0.53] { glow(box(n,0.41,0.43,0.025,0.62,1.22,z,ivory),color(0.75,0.50,0.23));box(n,1.25,0.045,0.04,-0.15,0.25,z*1.17,brass,metal:0.6) }
            cylinder(n,0.12,0.53,-0.64,1.56,0,iron,metal:0.4);cylinder(n,0.19,0.05,-0.64,1.84,0,brass,metal:0.5)
            let lamp=cylinder(n,0.12,0.06,-1.01,1.10,0,ivory);lamp.eulerAngles.z = .pi/2;glow(lamp,ivory)
            for i in 0..<6 { beam(n,from:SCNVector3(-1.12,0.46,Float(i-3)*0.16),to:SCNVector3(-1.29,0.25,Float(i-3)*0.18),radius:0.019,tint:brass) }
            return
        }
        detailBox(n,1.93,0.82,1.14,0,0.98,0,3)
        for z:Float in [-0.58,0.58] {
            for y:Float in [0.64,1.37] { box(n,1.96,0.025,0.028,0,y,z,brass,chamfer:0.007,metal:0.5) }
            for x:Float in [-0.66,-0.22,0.22,0.66] {
                box(n,0.34,0.48,0.035,x,1.10,z,brass,chamfer:0.03,metal:0.4)
                glow(box(n,0.28,0.39,0.041,x,1.10,z*1.014,color(0.48,0.65,0.64)),color(0.30,0.43,0.36))
                if item.kind == "sleeper" { for dx:Float in [-0.11,0.11] { box(n,0.06,0.37,0.01,x+dx,1.10,z*1.06,color(0.69,0.47,0.33)) } }
                if item.kind == "dining" { glow(sphere(n,0.035,x,0.98,z*1.06,ivory),ivory) }
                if item.kind == "library" { for j in 0..<4 { box(n,0.033,0.14,0.01,x+Float(j-2)*0.05,0.98,z*1.06,color(0.40+CGFloat(j)*0.1,0.30,0.21)) } }
            }
        }
        if item.kind == "garden" {
            detailBox(n,1.70,0.13,0.85,0,1.45,0,1)
            foliage(n,index:4,x:0,y:1.52,z:0,height:0.60)
            for x:Float in [-0.80,0.80] { for z:Float in [-0.50,0.50] { cylinder(n,0.025,0.73,x,1.73,z,brass) } }
            box(n,1.90,0.06,1.18,0,2.11,0,ivory)
        } else if item.kind == "observation" {
            box(n,1.90,0.34,1.1,0,1.63,0,color(0.36,0.59,0.62),chamfer:0.15,metal:0.35)
            for x:Float in [-0.72,-0.24,0.24,0.72] { box(n,0.025,0.035,1.07,x,1.81,0,brass) }
        } else {
            box(n,2.07,0.22,1.30,0,1.50,0,iron,chamfer:0.10,metal:0.3)
            for i in 0..<10 { box(n,0.025,0.024,1.17,Float(i)*0.2-0.9,1.617,0,color(0.35,0.42,0.42),chamfer:0.008) }
        }
        if level>=2 { for z:Float in [-0.59,0.59] { box(n,1.86,0.025,0.02,0,0.72,z,brass,metal:0.5) } }
        if level>=3 { for x:Float in [-0.93,0.93] { cylinder(n,0.025,0.95,x,1.05,0.63,brass,metal:0.6) } }
        if level>=4 { for x:Float in [-0.91,0.91] { glow(sphere(n,0.045,x,1.48,0.62,ivory),ivory) } }
    }
    static func premiumLighting(_ scene:SCNScene,mode:String) {
        let c=scene.rootNode.childNode(withName:"camera",recursively:false)?.camera
        c?.wantsHDR=true;c?.bloomIntensity=0.12;c?.bloomThreshold=1.1;c?.bloomBlurRadius=3
        c?.screenSpaceAmbientOcclusionIntensity=0.65;c?.screenSpaceAmbientOcclusionRadius=0.35
        let fill=SCNNode();fill.light=SCNLight();fill.light?.type = .omni;fill.light?.intensity=210
        fill.light?.color=color(0.62,0.77,0.92);fill.position=SCNVector3(-7,8,-5);scene.rootNode.addChildNode(fill)
        if mode == "interior" { scene.background.contents=color(0.23,0.31,0.30) }
        if mode == "train" { scene.fogColor=color(0.73,0.81,0.77);scene.fogStartDistance=32;scene.fogEndDistance=65 }
    }
    static func worldPlaque(_ n:SCNNode,item:GQWorldItem,mode:String) {
        let size=NSSize(width:512,height:94),im=NSImage(size:NSSize(width:512,height:94));im.lockFocus()
        color(0.08,0.17,0.19).withAlphaComponent(0.92).setFill();NSBezierPath(roundedRect:NSRect(origin:.zero,size:size),xRadius:24,yRadius:24).fill()
        let p=NSMutableParagraphStyle();p.alignment = .center
        let text=item.title+(item.level>0 ? " · \(item.level)" : " · +")
        (text as NSString).draw(in:NSRect(x:16,y:17,width:480,height:58),withAttributes:[.font:NSFont.systemFont(ofSize:39,weight:.medium),.foregroundColor:NSColor.white,.paragraphStyle:p]);im.unlockFocus()
        let g=SCNPlane(width:mode == "train" ? 1.75 : 2,height:0.37),m=mat(.white);m.diffuse.contents=im;m.lightingModel = .constant;m.isDoubleSided=true;g.materials=[m]
        let label=SCNNode(geometry:g);label.name="world-plaque";label.position=SCNVector3(0,2.55,0)
        label.constraints=[SCNBillboardConstraint()];label.castsShadow=false;n.addChildNode(label)
    }
    static func landscapeRidge(_ root:SCNNode,layer:Int,tint:NSColor) {
        let path=NSBezierPath();path.move(to:NSPoint(x:-35,y:0))
        for i in 0...30 {
            let x=CGFloat(i)*2.4-35
            let y=CGFloat(2+layer)+CGFloat(sin(Double(i)*0.8+Double(layer))*1.3)+CGFloat(i%3)*0.4
            path.line(to:NSPoint(x:x,y:y))
        }
        path.line(to:NSPoint(x:37,y:-2));path.close()
        let shape=SCNShape(path:path,extrusionDepth:2);shape.materials=[mat(tint)]
        let node=SCNNode(geometry:shape);node.position=SCNVector3(0,-0.5,-12-Float(layer)*5);root.addChildNode(node)
    }
    private static var surfaceImages:[String:NSImage]=[:]
    static func meadowMaterial(_ type:String) -> SCNMaterial {
        let m=mat(.white,rough:1)
        if type != "soil", let url=Bundle.main.url(forResource:"EstateMeadowV352",withExtension:"png"), let image=GQSharedArt.image(url) {
            m.diffuse.contents=image
            m.multiply.contents=type == "pasture" ? color(1,0.82,0.48) : color(0.80,0.94,0.76)
            return m
        }
        if let image=surfaceImages[type] { m.diffuse.contents=image; return m }
        let image=NSImage(size:NSSize(width:512,height:512)); image.lockFocus()
        let base = type == "farm" ? color(0.31,0.53,0.24) : type == "pasture" ? color(0.62,0.60,0.32) : color(0.29,0.19,0.12)
        base.setFill(); NSRect(x:0,y:0,width:512,height:512).fill()
        // Deterministic blades, flecks and grain; no enlarged fragments of old scenery.
        for i in 0..<2600 {
            let x=CGFloat((i*137+19)%512), y=CGFloat((i*83+i*i*7)%512)
            let light=CGFloat(i%7)/40
            base.blended(withFraction:light+0.08,of:i%3 == 0 ? .black : .white)!.setStroke()
            let p=NSBezierPath(); p.lineWidth=CGFloat(1+i%2)
            p.move(to:NSPoint(x:x,y:y)); p.line(to:NSPoint(x:x+CGFloat(i%5-2),y:y+CGFloat(2+i%7))); p.stroke()
        }
        image.unlockFocus(); surfaceImages[type]=image; m.diffuse.contents=image
        return m
    }
    static func beam(_ root:SCNNode, from a:SCNVector3, to b:SCNVector3, radius:CGFloat, tint:NSColor) {
        let length=sqrt(pow(b.x-a.x,2)+pow(b.y-a.y,2)+pow(b.z-a.z,2))
        let g=SCNCylinder(radius:radius,height:length); g.radialSegmentCount=8; g.materials=[mat(tint)]
        let n=SCNNode(geometry:g); n.position=SCNVector3((a.x+b.x)/2,(a.y+b.y)/2,(a.z+b.z)/2)
        n.look(at:b,up:SCNVector3(0,0,1),localFront:SCNVector3(0,1,0)); root.addChildNode(n)
    }
    static func finishTrain(_ n:SCNNode, kind:String, level:Int) {
        let brass=color(0.84,0.68,0.40), iron=color(0.31,0.39,0.42)
        switch kind {
        case "engine":
            for x:Float in [-0.9,0.9] { sphere(n,0.15,x,1.05,0.65,color(1,0.83,0.52)) }
            cylinder(n,0.27,0.20,-0.55,1.80,0,iron,metal:0.65)
            for z:Float in [-0.48,0.48] { box(n,1.82,0.04,0.07,0,0.72,z,brass,metal:0.40) }
        case "sleeper":
            for x:Float in [-0.57,0.57] { box(n,0.60,0.07,0.72,x,1.79,0,color(0.82,0.77,0.63),chamfer:0.07) }
            for z:Float in [-0.68,0.68] { box(n,0.26,0.12,0.03,0,1.28,z,brass,metal:0.40) }
        case "dining":
            for x:Float in [-0.6,0,0.6] { cylinder(n,0.10,0.05,x,1.81,0,color(0.97,0.88,0.62),metal:0.15) }
            for z:Float in [-0.68,0.68] { box(n,1.52,0.07,0.03,0,0.87,z,color(0.91,0.73,0.43)) }
        case "observation":
            box(n,1.50,0.48,0.89,0,1.91,0,color(0.43,0.70,0.76),chamfer:0.18,metal:0.22)
            for z:Float in [-0.47,0.47] { box(n,1.60,0.05,0.06,0,2.13,z,brass,metal:0.36) }
        case "garden":
            for x:Float in [-0.55,0,0.55] {
                cylinder(n,0.10,0.20,x,1.87,0,color(0.57,0.40,0.25))
                sphere(n,0.24,x,2.10,0,color(0.26,0.61,0.35))
                sphere(n,0.07,x+0.12,2.19,0,color(0.92,0.47,0.47))
            }
        case "library":
            for x:Float in [-0.55,-0.22,0.11,0.44] {
                box(n,0.23,0.30,0.45,x,1.92,0,color(0.38,0.44+CGFloat(x+0.55)*0.12,0.60),chamfer:0.02)
            }
            box(n,1.85,0.06,1.31,0,2.12,0,brass,metal:0.22)
        default: break
        }
        if level >= 3 { for x:Float in [-0.8,0.8] { sphere(n,0.07,x,1.78,0.52,brass,metal:0.4) } }
    }
    static func setTrainMotion(_ root:SCNNode,active:Bool) {
        root.childNode(withName:"train-motion",recursively:false)?.removeFromParentNode()
        root.childNode(withName:"train-station",recursively:false)?.isHidden=active
        root.enumerateChildNodes { node,_ in
            if node.name == "parked-sleeper" { node.isHidden=active }
            if node.name == "train-wheel" {
                node.removeAction(forKey:"roll")
                if active { node.runAction(.repeatForever(.rotateBy(x:0,y:0,z:2*CGFloat.pi,duration:0.8)),forKey:"roll") }
            }
        }
        guard active else { return }
        let motion=SCNNode();motion.name="train-motion";root.addChildNode(motion)
        // Periodic scenery flows past a coherent train. Each tile wraps outside the camera.
        for i in 0..<48 {
            let p=SCNNode();p.position.x=CGFloat(i)*0.5-12;motion.addChildNode(p)
            detailBox(p,0.15,0.075,1.8,0,-0.125,0,1)
            let x=p.position.x
            p.runAction(.repeatForever(.customAction(duration:4) { node,t in node.position.x = -12 + (x+12+CGFloat(t)*6).truncatingRemainder(dividingBy:24) }))
        }
        for i in 0..<16 {
            let tree=SCNNode();let initial=CGFloat(i)*3-24;tree.position.x=initial;motion.addChildNode(tree)
            foliage(tree,index:i%3==0 ? 2:1,x:0,y:-0.38,z:Float(i%2==0 ? -4.7:4.8),height:2.0+CGFloat(i%3)*0.45)
            tree.runAction(.repeatForever(.customAction(duration:8) { node,t in node.position.x = -24+(initial+24+CGFloat(t)*6).truncatingRemainder(dividingBy:48) }))
        }
        for i in 0..<7 {
            let puff=sphere(motion,0.10,-6.14,1.98,0,color(0.91,0.93,0.88));puff.opacity=0
            puff.runAction(.repeatForever(.sequence([.wait(duration:Double(i)*0.18),.group([
                .customAction(duration:1.4) { node,t in let q=CGFloat(t)/1.4;node.position=SCNVector3(-6.14+q*1.8,1.98+q*1.7,0);node.scale=SCNVector3(1+q*3,1+q*3,1+q*3);node.opacity=0.55*(1-q) }
            ]),.wait(duration:Double(6-i)*0.18)])))
        }
    }
}
