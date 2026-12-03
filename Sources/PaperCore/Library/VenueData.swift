import Foundation

/// 会议、期刊名称数据（由脚本生成后人工核对）
enum VenueData {
    /// CCF 等级：中国计算机学会推荐国际学术会议和期刊目录，第七版（2026-03-31 发布，2026-04-09 勘误）。
    /// 会议用第七版；期刊在官网 2022 更名版的基础上，按第七版公布的新增、升降级、移除、改名更新。
    /// 目录只针对长文，Workshop、Findings、短文、演示不算；CCF 说明不建议把它简单当作学术评价的依据。
    /// 每行：类型（C 会议 / J 期刊）|等级|简称|全称
    static let ccf = """
    C|A|PPoPP|ACM SIGPLAN Symposium on Principles & Practice of Parallel Programming
    C|A|FAST|USENIX Conference on File and Storage Technologies
    C|A|DAC|Design Automation Conference
    C|A|HPCA|IEEE International Symposium on High Performance Computer Architecture
    C|A|MICRO|IEEE/ACM International Symposium on Microarchitecture
    C|A|SC|International Conference for High Performance Computing, Networking, Storage, and Analysis
    C|A|ASPLOS|International Conference on Architectural Support for Programming Languages and Operating Systems
    C|A|ISCA|International Symposium on Computer Architecture
    C|A|USENIX ATC|ACM SIGOPS Annual Technical Conference
    C|A|EuroSys|European Conference on Computer Systems
    C|A|HPDC|The International ACM Symposium on High-Performance Parallel and Distributed Computing
    C|B|SoCC|ACM Symposium on Cloud Computing
    C|B|SPAA|ACM Symposium on Parallelism in Algorithms and Architectures
    C|B|PODC|ACM Symposium on Principles of Distributed Computing
    C|B|FPGA|ACM/SIGDA International Symposium on Field-Programmable Gate Arrays
    C|B|CGO|The International Symposium on Code Generation and Optimization
    C|B|DATE|Design, Automation & Test in Europe
    C|B|Hot Chips|Hot Chips: A Symposium on High Performance Chips
    C|B|CLUSTER|IEEE International Conference on Cluster Computing
    C|B|ICCD|International Conference on Computer Design
    C|B|ICCAD|International Conference on Computer-Aided Design
    C|B|ICDCS|IEEE International Conference on Distributed Computing Systems
    C|B|CODES+ISSS|International Conference on Hardware/Software Co-design and System Synthesis
    C|B|HiPEAC|International Conference on High Performance and Embedded Architectures and Compilers
    C|B|SIGMETRICS|International Conference on Measurement and Modeling of Computer Systems
    C|B|PACT|International Conference on Parallel Architectures and Compilation Techniques
    C|B|ICPP|International Conference on Parallel Processing
    C|B|ICS|International Conference on Supercomputing
    C|B|VEE|International Conference on Virtual Execution Environments
    C|B|IPDPS|IEEE International Parallel & Distributed Processing Symposium
    C|B|Performance|International Symposium on Computer Performance, Modeling, Measurements and Evaluation
    C|B|ITC|International Test Conference
    C|B|LISA|Large Installation System Administration Conference
    C|B|MSST|Mass Storage Systems and Technologies
    C|B|RTAS|IEEE Real-Time and Embedded Technology and Applications Symposium
    C|B|Euro-Par|European Conference on Parallel and Distributed Computing
    C|B|ISCAS|IEEE International Symposium on Circuits and Systems
    C|C|CF|ACM International Conference on Computing Frontiers
    C|C|SYSTOR|ACM International Systems and Storage Conference
    C|C|NOCS|ACM/IEEE International Symposium on Networks-on-Chip
    C|C|ASAP|IEEE International Conference on Application-Specific Systems, Architectures, and Processors
    C|C|ASP-DAC|Asia and South Pacific Design Automation Conference
    C|C|ETS|IEEE European Test Symposium
    C|C|FPL|International Conference on Field-Programmable Logic and Applications
    C|C|FCCM|IEEE Symposium on Field-Programmable Custom Computing Machines
    C|C|GLSVLSI|Great Lakes Symposium on VLSI
    C|C|ATS|IEEE Asian Test Symposium
    C|C|HPCC|IEEE International Conference on High Performance Computing and Communications
    C|C|HiPC|IEEE International Conference on High Performance Computing, Data and Analytics
    C|C|MASCOTS|International Symposium on Modeling, Analysis, and Simulation of Computer and Telecommunication Systems
    C|C|ISPA|IEEE International Symposium on Parallel and Distributed Processing with Applications
    C|C|CCGRID|IEEE/ACM International Symposium on Cluster, Cloud and Grid Computing
    C|C|NPC|IFIP International Conference on Network and Parallel Computing
    C|C|ICA3PP|International Conference on Algorithms and Architectures for Parallel Processing
    C|C|CASES|International Conference on Compilers, Architectures, and Synthesis for Embedded Systems
    C|C|FPT|International Conference on Field-Programmable Technology
    C|C|ICPADS|International Conference on Parallel and Distributed Systems
    C|C|ISLPED|International Symposium on Low Power Electronics and Design
    C|C|ISPD|International Symposium on Physical Design
    C|C|HOTI|IEEE Symposium on High-Performance Interconnects
    C|C|VTS|IEEE VLSI Test Symposium
    C|C|ITC-Asia|International Test Conference in Asia
    C|C|SEC|ACM/IEEE Symposium on Edge Computing
    C|C|NAS|International Conference on Networking, Architecture and Storages
    C|C|HotStorage|HotStorage
    C|C|APPT|International Symposium on Advanced Parallel Processing Technology
    C|C|JCC|International Conference on JointCloud Computing
    C|A|SIGCOMM|ACM International Conference on Applications, Technologies, Architectures, and Protocols for Computer Communication
    C|A|MobiCom|ACM International Conference on Mobile Computing and Networking
    C|A|INFOCOM|IEEE International Conference on Computer Communications
    C|A|NSDI|Symposium on Network System Design and Implementation
    C|B|SenSys|ACM Conference on Embedded Networked Sensor Systems
    C|B|CoNEXT|ACM International Conference on Emerging Networking Experiments and Technologies
    C|B|SECON|IEEE International Conference on Sensing, Communication, and Networking
    C|B|IPSN|International Conference on Information Processing in Sensor Networks
    C|B|MobiSys|ACM International Conference on Mobile Systems, Applications, and Services
    C|B|ICNP|IEEE International Conference on Network Protocols
    C|B|MobiHoc|International Symposium on Theory, Algorithmic Foundations, and Protocol Design for Mobile Networks and Mobile Computing
    C|B|NOSSDAV|International Workshop on Network and Operating System Support for Digital Audio and Video
    C|B|IWQoS|IEEE/ACM International Workshop on Quality of Service
    C|B|IMC|ACM Internet Measurement Conference
    C|C|ANCS|ACM/IEEE Symposium on Architectures for Networking and Communication Systems
    C|C|APNOMS|Asia-Pacific Network Operations and Management Symposium
    C|C|FORTE|International Conference on Formal Techniques for Distributed Objects, Components, and Systems
    C|C|LCN|IEEE Conference on Local Computer Networks
    C|C|GLOBECOM|IEEE Global Communications Conference
    C|C|ICC|IEEE International Conference on Communications
    C|C|ICCCN|IEEE International Conference on Computer Communications and Networks
    C|C|MASS|IEEE International Conference on Mobile Adhoc and Sensor Systems
    C|C|P2P|IEEE International Conference on Peer-to-Peer Computing
    C|C|IPCCC|IEEE International Performance Computing and Communications Conference
    C|C|WoWMoM|IEEE International Symposium on a World of Wireless, Mobile and Multimedia Networks
    C|C|ISCC|IEEE Symposium on Computers and Communications
    C|C|WCNC|IEEE Wireless Communications and Networking Conference
    C|C|Networking|IFIP International Conferences on Networking
    C|C|IM|IFIP/IEEE International Symposium on Integrated Network Management
    C|C|MSN|International Conference on Mobility, Sensing and Networking
    C|C|MSWiM|International Conference on Modeling, Analysis and Simulation of Wireless and Mobile Systems
    C|C|WASA|The International Conference on Wireless Artificial Intelligent Computing Systems and Applications
    C|C|HotNets|ACM The Workshop on Hot Topics in Networks
    C|C|APNet|Asia-Pacific Workshop on Networking
    C|A|CCS|ACM Conference on Computer and Communications Security
    C|A|EUROCRYPT|International Conference on the Theory and Applications of Cryptographic Techniques
    C|A|S&P|IEEE Symposium on Security and Privacy
    C|A|CRYPTO|International Cryptology Conference
    C|A|USENIX Security|USENIX Security Symposium
    C|A|NDSS|Network and Distributed System Security Symposium
    C|B|ACSAC|Annual Computer Security Applications Conference
    C|B|ASIACRYPT|Annual International Conference on the Theory and Application of Cryptology and Information Security
    C|B|ESORICS|European Symposium on Research in Computer Security
    C|B|FSE|Fast Software Encryption
    C|B|CSFW|IEEE Computer Security Foundations Workshop
    C|B|SRDS|IEEE International Symposium on Reliable Distributed Systems
    C|B|CHES|International Conference on Cryptographic Hardware and Embedded Systems
    C|B|DSN|International Conference on Dependable Systems and Networks
    C|B|RAID|International Symposium on Recent Advances in Intrusion Detection
    C|B|PKC|International Workshop on Practice and Theory in Public Key Cryptography
    C|B|TCC|Theory of Cryptography Conference
    C|C|WiSec|ACM Conference on Security and Privacy in Wireless and Mobile Networks
    C|C|SACMAT|ACM Symposium on Access Control Models and Technologies
    C|C|DRM|ACM Workshop on Digital Rights Management
    C|C|IH&MMSec|ACM Workshop on Information Hiding and Multimedia Security
    C|C|ACNS|International Conference on Applied Cryptography and Network Security
    C|C|AsiaCCS|ACM Asia Conference on Computer and Communications Security
    C|C|ACISP|Australasia Conference on Information Security and Privacy
    C|C|CT-RSA|The Cryptographer's Track at RSA Conference
    C|C|DIMVA|Conference on Detection of Intrusions and Malware & Vulnerability Assessment
    C|C|DFRWS|Digital Forensic Research Workshop
    C|C|FC|Financial Cryptography and Data Security
    C|C|TrustCom|IEEE International Conference on Trust, Security and Privacy in Computing and Communications
    C|C|SEC|IFIP International Information Security Conference
    C|C|IFIP WG 11.9|IFIP Working Group 11.9 International Conference on Digital Forensics
    C|C|ISC|Information Security Conference
    C|C|ICDF2C|International Conference on Digital Forensics & Cyber Crime
    C|C|ICICS|International Conference on Information and Communications Security
    C|C|SecureComm|International Conference on Security and Privacy in Communication Networks
    C|C|NSPW|New Security Paradigms Workshop
    C|C|PAM|Passive and Active Measurement Conference
    C|C|PETS|Privacy Enhancing Technologies Symposium
    C|C|SAC|Selected Areas in Cryptography
    C|C|SOUPS|Symposium On Usable Privacy and Security
    C|C|HotSec|USENIX Workshop on Hot Topics in Security
    C|C|EuroS&P|IEEE European Symposium on Security and Privacy
    C|C|Inscrypt|International Conference on Information Security and Cryptology
    C|C|CODASPY|Conference on Data and Application Security and Privacy
    C|C|BlockSys|International Conference on Blockchain, Artificial Intelligence, and Trustworthy Systems
    C|C|CSCloud|International Conference on Cyber Security and Cloud Computing
    C|A|PLDI|ACM SIGPLAN Conference on Programming Language Design and Implementation
    C|A|POPL|ACM SIGPLAN-SIGACT Symposium on Principles of Programming Languages
    C|A|FSE|ACM International Conference on the Foundations of Software Engineering
    C|A|SOSP|ACM Symposium on Operating Systems Principles
    C|A|OOPSLA|Conference on Object-Oriented Programming Systems, Languages, and Applications
    C|A|ASE|International Conference on Automated Software Engineering
    C|A|ICSE|International Conference on Software Engineering
    C|A|ISSTA|International Symposium on Software Testing and Analysis
    C|A|OSDI|USENIX Symposium on Operating Systems Design and Implementation
    C|A|FM|International Symposium on Formal Methods
    C|B|ECOOP|European Conference on Object-Oriented Programming
    C|B|ETAPS|European Joint Conferences on Theory and Practice of Software
    C|B|ICPC|IEEE International Conference on Program Comprehension
    C|B|RE|IEEE International Requirements Engineering Conference
    C|B|CAiSE|International Conference on Advanced Information Systems Engineering
    C|B|ICFP|ACM SIGPLAN International Conference on Function Programming
    C|B|LCTES|ACM SIGPLAN/SIGBED International Conference on Languages, Compilers and Tools for Embedded Systems
    C|B|MoDELS|ACM/IEEE International Conference on Model Driven EngineeringLanguages and Systems
    C|B|CP|International Conference on Principles and Practice of Constraint Programming
    C|B|ICSOC|International Conference on Service Oriented Computing
    C|B|SANER|IEEE International Conference on Software Analysis, Evolution, and Reengineering
    C|B|ICSME|International Conference on Software Maintenance and Evolution
    C|B|VMCAI|International Conference on Verification, Model Checking and Abstract Interpretation
    C|B|ICWS|IEEE International Conference on Web Services
    C|B|Middleware|International Middleware Conference
    C|B|SAS|International Static Analysis Symposium
    C|B|ESEM|International Symposium on Empirical Software Engineering and Measurement
    C|B|ISSRE|IEEE International Symposium on Software Reliability Engineering
    C|B|HotOS|USENIX Workshop on Hot Topics in Operating Systems
    C|B|CC|International Conference on Compiler Construction
    C|C|PEPM|ACM SIGPLAN Workshop on Partial Evaluation and Program Manipulation
    C|C|PASTE|ACMSIGPLAN-SIGSOFT Workshop on Program Analysis for Software Tools and Engineering
    C|C|APLAS|Asian Symposium on Programming Languages and Systems
    C|C|APSEC|Asia-Pacific Software Engineering Conference
    C|C|EASE|International Conference on Evaluation and Assessment in Software Engineering
    C|C|ICECCS|International Conference on Engineering of Complex Computer Systems
    C|C|ICST|IEEE International Conference on Software Testing, Verification and Validation
    C|C|ISPASS|IEEE International Symposium on Performance Analysis of Systems and Software
    C|C|SCAM|IEEE International Working Conference on Source Code Analysis and Manipulation
    C|C|COMPSAC|International Computer Software and Applications Conference
    C|C|ICFEM|International Conference on Formal Engineering Methods
    C|C|SSE|IEEE International Conference on Software Services Engineering
    C|C|ICSSP|International Conference on Software and System Process
    C|C|SEKE|International Conference on Software Engineering and Knowledge Engineering
    C|C|QRS|International Conference on Software Quality, Reliability and Security
    C|C|ICSR|International Conference on Software Reuse
    C|C|ICWE|International Conference on Web Engineering
    C|C|SPIN|International Symposium on Model Checking of Software
    C|C|ATVA|International Symposium on Automated Technology for Verification and Analysis
    C|C|LOPSTR|International Symposium on Logic-based Program Synthesis and Transformation
    C|C|TASE|Theoretical Aspects of Software Engineering Conference
    C|C|MSR|Mining Software Repositories
    C|C|REFSQ|Requirements Engineering: Foundation for Software Quality
    C|C|WICSA|Working IEEE/IFIP Conference on Software Architecture
    C|C|Internetware|Asia-Pacific Symposium on Internetware
    C|C|RV|International Conference on Runtime Verification
    C|C|MEMOCODE|International Conference on Formal Methods and Models for Co-Design
    C|A|SIGMOD|ACM SIGMOD Conference
    C|A|KDD|ACM SIGKDD Conference on Knowledge Discovery and Data Mining
    C|A|ICDE|IEEE International Conference on Data Engineering
    C|A|SIGIR|International ACM SIGIR Conference on Research and Development in Information Retrieval
    C|A|VLDB|International Conference on Very Large Data Bases
    C|B|CIKM|ACM International Conference on Information and Knowledge Management
    C|B|WSDM|ACM International Conference on Web Search and Data Mining
    C|B|PODS|ACM SIGMOD-SIGACT-SIGAI Symposium on Principles of Database Systems
    C|B|DASFAA|International Conference on Database Systems for Advanced Applications
    C|B|ECML-PKDD|European Conference on Machine Learning and Principles and Practice of Knowledge Discovery in Databases
    C|B|ISWC|IEEE International Semantic Web Conference
    C|B|ICDM|IEEE International Conference on Data Mining
    C|B|ICDT|International Conference on Database Theory
    C|B|EDBT|International Conference on Extending Database Technology
    C|B|CIDR|Conference on Innovative Data Systems Research
    C|B|SDM|SIAM International Conference on Data Mining
    C|B|RecSys|ACM Conference on Recommender Systems
    C|B|WISE|Web Information Systems Engineering Conference
    C|C|APWeb|Asia Pacific Web Conference
    C|C|DEXA|International Conference on Database and Expert System Applications
    C|C|ECIR|European Conference on Information Retrieval
    C|C|ESWC|Extended Semantic Web Conference
    C|C|WebDB|International Workshop on Web and Databases
    C|C|ER|International Conference on Conceptual Modeling
    C|C|MDM|International Conference on Mobile Data Management
    C|C|SSDBM|International Conference on Scientific and Statistical Database Management
    C|C|WAIM|International Conference on Web Age Information Management
    C|C|SSTD|International Symposium on Spatial and Temporal Databases
    C|C|PAKDD|Pacific-Asia Conference on Knowledge Discovery and Data Mining
    C|C|ADMA|International Conference on Advanced Data Mining and Applications
    C|C|WISA|Web Information Systems and Applications
    C|A|STOC|ACM Symposium on the Theory of Computing
    C|A|SODA|ACM-SIAM Symposium on Discrete Algorithms
    C|A|CAV|International Conference on Computer Aided Verification
    C|A|FOCS|IEEE Annual Symposium on Foundations of Computer Science
    C|A|LICS|ACM/IEEE Symposium on Logic in Computer Science
    C|B|SoCG|International Symposium on Computational Geometry
    C|B|ESA|European Symposium on Algorithms
    C|B|CCC|Conference on Computational Complexity
    C|B|ICALP|International Colloquium on Automata, Languages and Programming
    C|B|CADE|Conference on Automated Deduction
    C|B|CONCUR|International Conference on Concurrency Theory
    C|B|HSCC|International Conference on Hybrid Systems: Computation and Control
    C|B|SAT|International Conference on Theory and Applications of Satisfiability Testing
    C|B|COCOON|International Computing and Combinatorics Conference
    C|B|FMCAD|Formal Methods in Computer-Aided Design
    C|C|CSL|Computer Science Logic
    C|C|FSTTCS|Foundations of Software Technology and Theoretical Computer Science
    C|C|DSAA|IEEE International Conference on Data Science and Advanced Analytics
    C|C|ICTAC|International Colloquium on Theoretical Aspects of Computing
    C|C|IPCO|International Conference on Integer Programming and Combinatorial Optimization
    C|C|FSCD|International Conference on Formal Structures for Computation and Deduction
    C|C|ISAAC|International Symposium on Algorithms and Computation
    C|C|MFCS|International Conference on Mathematical Foundations of Computer Science
    C|C|STACS|Symposium on Theoretical Aspects of Computer Science
    C|C|SETTA|International Symposium on Software Engineering: Theories, Tools, and Applications
    C|A|ACM MM|ACM International Conference on Multimedia
    C|A|SIGGRAPH|ACM Special Interest Group on Computer Graphics
    C|A|VR|IEEE Conference on Virtual Reality and 3D User Interfaces
    C|A|IEEE VIS|IEEE Visualization Conference
    C|B|ICMR|ACM SIGMM International Conference on Multimedia Retrieval
    C|B|I3D|ACM SIGGRAPH Symposium on Interactive 3D Graphics and Games
    C|B|SCA|ACM SIGGRAPH/Eurographics Symposium on Computer Animation
    C|B|DCC|Data Compression Conference
    C|B|Eurographics|Annual Conference of the European Association for Computer Graphics
    C|B|EuroVis|Eurographics Conference on Visualization
    C|B|SGP|Eurographics Symposium on Geometry Processing
    C|B|EGSR|Eurographics Symposium on Rendering
    C|B|ICASSP|IEEE International Conference on Acoustics, Speech and Signal Processing
    C|B|ICME|IEEE International Conference on Multimedia & Expo
    C|B|ISMAR|International Symposium on Mixed and Augmented Reality
    C|B|PG|Pacific Conference on Computer Graphics and Applications
    C|B|SPM|Symposium on Solid and Physical Modeling
    C|B|INTERSPEECH|Conference of the International Speech Communication Association
    C|C|VRST|ACM Symposium on Virtual Reality Software and Technology
    C|C|CASAXR|International Conference on Computer Animation, Social Agents, and Extended Reality
    C|C|CGI|Computer Graphics International
    C|C|GMP|Geometric Modeling and Processing
    C|C|PacificVis|IEEE Pacific Visualization Symposium
    C|C|3DV|International Conference on 3D Vision
    C|C|CAD/Graphics|International Conference on Computer-Aided Design and Computer Graphics Processing
    C|C|ICIP|IEEE International Conference on Image Processing
    C|C|MMM|International Conference on Multimedia Modeling
    C|C|MMAsia|ACM Multimedia Asia
    C|C|SMI|Shape Modeling International
    C|C|CVM|Computational Visual Media
    C|C|PRCV|Chinese Conference on Pattern Recognition and Computer Vision
    C|C|ICIG|International Conference on Image and Graphics
    C|C|NCMMSC|National Conference on Man-Machine Speech Communication
    C|C|ASRU|Automatic Speech Recognition and Understanding Workshop
    C|C|SLT|Spoken Language Technology
    C|A|AAAI|AAAI Conference on Artificial Intelligence
    C|A|NeurIPS|Conference on Neural Information Processing Systems
    C|A|ACL|Annual Meeting of the Association for Computational Linguistics
    C|A|CVPR|IEEE/CVF Computer Vision and Pattern Recognition Conference
    C|A|ICCV|International Conference on Computer Vision
    C|A|ICML|International Conference on Machine Learning
    C|A|ICLR|International Conference on Learning Representations
    C|B|COLT|Annual Conference on Computational Learning Theory
    C|B|EMNLP|Conference on Empirical Methods in Natural Language Processing
    C|B|ECAI|European Conference on Artificial Intelligence
    C|B|ECCV|European Conference on Computer Vision
    C|B|ICRA|IEEE International Conference on Robotics and Automation
    C|B|ICAPS|International Conference on Automated Planning and Scheduling
    C|B|ICCBR|International Conference on Case-Based Reasoning
    C|B|COLING|International Conference on Computational Linguistics
    C|B|KR|International Conference on Principles of Knowledge Representation and Reasoning
    C|B|UAI|Conference on Uncertainty in Artificial Intelligence
    C|B|AAMAS|International Joint Conference on Autonomous Agents and Multi-agent Systems
    C|B|PPSN|Parallel Problem Solving from Nature
    C|B|NAACL|North American Chapter of the Association for Computational Linguistics
    C|B|IJCAI|International Joint Conference on Artificial Intelligence
    C|C|AISTATS|International Conference on Artificial Intelligence and Statistics
    C|C|ACCV|Asian Conference on Computer Vision
    C|C|ACML|Asian Conference on Machine Learning
    C|C|BMVC|British Machine Vision Conference
    C|C|NLPCC|CCF International Conference on Natural Language Processing and Chinese Computing
    C|C|CoNLL|Conference on Computational Natural Language Learning
    C|C|GECCO|Genetic and Evolutionary Computation Conference
    C|C|ICTAI|IEEE International Conference on Tools with Artificial Intelligence
    C|C|IROS|IEEE/RSJ International Conference on Intelligent Robots and Systems
    C|C|ALT|International Conference on Algorithmic Learning Theory
    C|C|ICANN|International Conference on Artificial Neural Networks
    C|C|FG|IEEE International Conference on Automatic Face and Gesture Recognition
    C|C|ICDAR|International Conference on Document Analysis and Recognition
    C|C|ILP|International Conference on Inductive Logic Programming
    C|C|KSEM|International conference on Knowledge Science, Engineering and Management
    C|C|ICONIP|International Conference on Neural Information Processing
    C|C|ICPR|International Conference on Pattern Recognition
    C|C|IJCB|International Joint Conference on Biometrics
    C|C|IJCNN|International Joint Conference on Neural Networks
    C|C|PRICAI|Pacific Rim International Conference on Artificial Intelligence
    C|C|IEEE CEC|Congress on Evolutionary Computation
    C|C|DAI|International Conference on Distributed Artificial Intelligence
    C|A|CSCW|ACM Conference On Computer-Supported Cooperative Work And Social Computing
    C|A|CHI|ACM Conference on Human Factors in Computing Systems
    C|A|UbiComp|ACM international joint conference on Pervasive and Ubiquitous Computing
    C|A|UIST|ACM Symposium on User Interface Software and Technology
    C|B|GROUP|ACM International Conference on Supporting Group Work
    C|B|IUI|ACM International Conference on Intelligent User Interfaces
    C|B|ISS|ACM International Conference on Interactive Surfaces and Spaces
    C|B|ECSCW|European Conference on Computer Supported Cooperative Work
    C|B|PERCOM|IEEE International Conference on Pervasive Computing and Communications
    C|B|MobileHCI|ACM International Conference on Mobile Human- Computer Interaction
    C|B|ICWSM|The International AAAI Conference on Web and Social Media
    C|C|DIS|ACM SIGCHI Conference on Designing Interactive Systems
    C|C|ICMI|ACM International Conference on Multimodal Interaction
    C|C|ASSETS|International ACM SIGACCESS Conference on Computers and Accessibility
    C|C|GI|Graphics Interface
    C|C|UIC|IEEE International Conference on Ubiquitous Intelligence and Computing
    C|C|WHC|IEEE World Haptics Conference
    C|C|INTERACT|International Conference on Human- Computer Interaction of International Federation for Information Processing
    C|C|IDC|ACM Interaction Design and Children
    C|C|CollaborateCom|International Conference on Collaborative Computing: Networking, Applications and Worksharing
    C|C|CSCWD|International Conference on Computer Supported Cooperative Work in Design
    C|C|CoopIS|International Conference on Cooperative Information Systems
    C|C|MobiQuitous|International Conference on Mobile and Ubiquitous Systems: Computing, Networking and Services
    C|C|AVI|International Working Conference on Advanced Visual Interfaces
    C|C|GPC|Conference on Green, Pervasive and Cloud Computing
    C|C|ICXR|CCF International Conference on Extended Reality
    C|A|WWW|The Web Conference
    C|A|RTSS|IEEE Real-Time Systems Symposium
    C|B|CogSci|Annual Meeting of the Cognitive Science Society
    C|B|BIBM|IEEE International Conference on Bioinformatics and Biomedicine
    C|B|EMSOFT|International Conference on Embedded Software
    C|B|ISMB|International conference on Intelligent Systems for Molecular Biology
    C|B|RECOMB|Annual International Conference on Research in Computational Molecular Biology
    C|B|MICCAI|International Conference on Medical Image Computing and Computer-Assisted Intervention
    C|B|WINE|Conference on Web and Internet Economics
    C|C|AMIA|American Medical Informatics Association Annual Symposium
    C|C|APBC|Asia Pacific Bioinformatics Conference
    C|C|IEEE BigData|IEEE International Conference on Big Data
    C|C|IEEE CLOUD|IEEE International Conference on Cloud Computing
    C|C|SMC|IEEE International Conference on Systems, Man, and Cybernetics
    C|C|COSIT|International Conference on Spatial Information Theory
    C|C|ISBRA|International Symposium on Bioinformatics Research and Applications
    C|C|SAGT|International Symposium on Algorithmic Game Theory
    C|C|SIGSPATIAL|ACM Special Interest Group on Spatial Information
    C|C|ICIC|International Conference on Intelligent Computing
    C|C|ICSS|International Conference on Service Science
    C|C|AFT|Advances in Financial Technologies
    C|C|IJTCS-FAW|International Joint Conference on Theoretical Computer Science - Frontier of Algorithmic Wisdom
    J|A|AI|Artificial Intelligence
    J|A|TPAMI|IEEE Transactions on Pattern Analysis and Machine Intelligence
    J|A|IJCV|International Journal of Computer Vision
    J|A|JMLR|Journal of Machine Learning Research
    J|B|TAP|ACM Transactions on Applied Perception
    J|B|AAMAS|Autonomous Agents and Multi-Agent Systems
    J|B|Computational Linguistics|Computational Linguistics
    J|B|CVIU|Computer Vision and Image Understanding
    J|B|DKE|Data & Knowledge Engineering
    J|B|Evolutionary Computation|Evolutionary Computation
    J|B|TAC|IEEE Transactions on Affective Computing
    J|B|TASLP|IEEE Transactions on Audio, Speech and Language Processing
    J|B|IEEE Transactions on Cybernetics|IEEE Transactions on Cybernetics
    J|B|TEC|IEEE Transactions on Evolutionary Computation
    J|B|TFS|IEEE Transactions on Fuzzy Systems
    J|B|TNNLS|IEEE Transactions on Neural Networks and Learning Systems
    J|B|IJAR|International Journal of Approximate Reasoning
    J|B|JAIR|Journal of Artificial Intelligence Research
    J|B|Journal of Automated Reasoning|Journal of Automated Reasoning
    J|B|JSLHR|Journal of Speech, Language, and Hearing Research
    J|B|Machine Learning|Machine Learning
    J|B|Neural Computation|Neural Computation
    J|B|Neural Networks|Neural Networks
    J|B|PR|Pattern Recognition
    J|B|TACL|Transactions of the Association for Computational Linguistics
    J|C|TALLIP|ACM Transactions on Asian and Low-Resource Language Information Processing
    J|C|Applied Intelligence|Applied Intelligence
    J|C|AIM|Artificial Intelligence in Medicine
    J|C|Artificial Life|Artificial Life
    J|C|Computational Intelligence|Computational Intelligence
    J|C|Computer Speech & Language|Computer Speech & Language
    J|C|Connection Science|Connection Science
    J|C|DSS|Decision Support Systems
    J|C|EAAI|Engineering Applications of Artificial Intelligence
    J|C|Expert Systems|Expert Systems
    J|C|ESWA|Expert Systems with Applications
    J|C|Fuzzy Sets and Systems|Fuzzy Sets and Systems
    J|C|TG|IEEE Transactions on Games
    J|C|IET-CVI|IET Computer Vision
    J|C|IET Signal Processing|IET Signal Processing
    J|C|IVC|Image and Vision Computing
    J|C|IDA|Intelligent Data Analysis
    J|C|IJCIA|International Journal of Computational Intelligence and Applications
    J|C|IJIS|International Journal of Intelligent Systems
    J|C|IJNS|International Journal of Neural Systems
    J|C|IJPRAI|International Journal of Pattern Recognition and Artificial Intelligence
    J|C|IJUFKS|International Journal of Uncertainty, Fuzziness and Knowledge-Based Systems
    J|C|IJDAR|International Journal on Document Analysis and Recognition
    J|C|JETAI|Journal of Experimental and Theoretical Artificial Intelligence
    J|C|KBS|Knowledge-Based Systems
    J|C|Machine Translation|Machine Translation
    J|C|Machine Vision and Applications|Machine Vision and Applications
    J|C|Natural Computing|Natural Computing
    J|C|NLE|Natural Language Engineering
    J|C|NCA|Neural Computing and Applications
    J|C|NPL|Neural Processing Letters
    J|C|Neurocomputing|Neurocomputing
    J|C|PAA|Pattern Analysis and Applications
    J|C|PRL|Pattern Recognition Letters
    J|C|Soft Computing|Soft Computing
    J|C|WI|Web Intelligence
    J|C|TIIS|ACM Transactions on Interactive Intelligent Systems
    J|A|TOCS|ACM Transactions on Computer Systems
    J|A|TOS|ACM Transactions on Storage
    J|A|TCAD|IEEE Transactions on Computer-Aided Design of Integrated Circuits and Systems
    J|A|TC|IEEE Transactions on Computers
    J|A|TPDS|IEEE Transactions on Parallel and Distributed Systems
    J|A|TACO|ACM Transactions on Architecture and Code Optimization
    J|B|TAAS|ACM Transactions on Autonomous and Adaptive Systems
    J|B|TODAES|ACM Transactions on Design Automation of Electronic Systems
    J|B|TECS|ACM Transactions on Embedded Computing Systems
    J|B|TRETS|ACM Transactions on Reconfigurable Technology and Systems
    J|B|TVLSI|IEEE Transactions on Very Large Scale Integration (VLSI) Systems
    J|B|JPDC|Journal of Parallel and Distributed Computing
    J|B|JSA|Journal of Systems Architecture: Embedded Software Design
    J|B|Parallel Computing|Parallel Computing
    J|B|Performance Evaluation: An International Journal|Performance Evaluation: An International Journal
    J|C|JETC|ACM Journal on Emerging Technologies in Computing Systems
    J|C|Concurrency and Computation: Practice and Experience|Concurrency and Computation: Practice and Experience
    J|C|DC|Distributed Computing
    J|C|FGCS|Future Generation Computer Systems
    J|B|TCC|IEEE Transactions on Cloud Computing
    J|C|Integration|Integration, the VLSI Journal
    J|C|JETTA|Journal of Electronic Testing-Theory and Applications
    J|C|JGC|The Journal of Grid computing
    J|C|RTS|Real-Time Systems
    J|C|TJSC|The Journal of Supercomputing
    J|C|TCASI|IEEE Transactions on Circuits and Systems I: Regular Papers
    J|C|CCF-THPC|CCF Transactions on High Performance Computing
    J|C|TSUSC|IEEE Transactions on Sustainable Computing
    J|A|TOG|ACM Transactions on Graphics
    J|A|TIP|IEEE Transactions on Image Processing
    J|A|TVCG|IEEE Transactions on Visualization and Computer Graphics
    J|B|TOMM|ACM Transactions on Multimedia Computing,Communications and Applications
    J|B|CAGD|Computer Aided Geometric Design
    J|B|CGF|Computer Graphics Forum
    J|B|CAD|Computer-Aided Design
    J|C|GM|Graphical Models
    J|B|TCSVT|IEEE Transactions on Circuits and Systems for Video Technology
    J|A|TMM|IEEE Transactions on Multimedia
    J|B|JASA|The Journal of the Acoustical Society of America
    J|B|SIIMS|SIAM Journal on Imaging Sciences
    J|B|SPECOM|Speech Communication
    J|C|CGTA|Computational Geometry: Theory and Applications
    J|C|CAVW|computer animation & virtual worlds
    J|C|C&G|Computers & Graphics
    J|C|DCG|Discrete & Computational Geometry
    J|C|SPL|IEEE Signal Processing Letters
    J|C|IET-IPR|IET Image Processing
    J|C|JVCIR|Journal of Visual Communication and Image Representation
    J|C|MS|Multimedia Systems
    J|C|MTA|Multimedia Tools and Applications
    J|C|SIGPRO|Signal Processing
    J|C|IMAGE|Signal Processing: Image Communication
    J|C|TVC|The Visual Computer
    J|B|CVMJ|Computational Visual Media
    J|A|JSAC|IEEE Journal on Selected Areas in Communications
    J|A|TMC|IEEE Transactions on Mobile Computing
    J|A|TON|IEEE Transactions on Networking
    J|B|TOIT|ACM Transactions on Internet Technology
    J|B|TOMM|ACM Transactions on Multimedia Computing, Communications and Applications
    J|B|TOSN|ACM Transactions on Sensor Networks
    J|B|CN|Computer Networks
    J|B|TCOM|IEEE Transactions on Communications
    J|B|TWC|IEEE Transactions on Wireless Communications
    J|C|Ad hoc Networks|Ad hoc Networks
    J|C|CC|Computer Communications
    J|C|TNSM|IEEE Transactions on Network and Service Management
    J|C|IET Communications|IET Communications
    J|C|JNCA|Journal of Network and Computer Applications
    J|C|MONET|Mobile Networks and Applications
    J|C|Networks|Networks
    J|C|PPNA|Peer-to-Peer Networking and Applications
    J|C|WCMC|Wireless Communications and Mobile Computing
    J|C|Wireless Networks|Wireless Networks
    J|C|IOT|IEEE Internet of Things Journal
    J|A|JACM|Journal of the ACM
    J|A|Proc. IEEE|Proceedings of the IEEE
    J|A|SCIS|Science China Information Sciences
    J|A|Bioinformatics|Bioinformatics
    J|B|Briefings in Bioinformatics|Briefings in Bioinformatics
    J|B|Cognition|Cognition
    J|B|T-ASE|IEEE Transactions on Automation Science and Engineering
    J|B|TGARS|IEEE Transactions on Geoscience and Remote Sensing
    J|B|T-ITS|IEEE Transactions on Intelligent Transportation Systems
    J|B|TMI|IEEE Transactions on Medical Imaging
    J|B|T-RO|IEEE Transactions on Robotics
    J|B|TCBB|IEEE-ACM Transactions on Computational Biology and Bioinformatics
    J|B|JCST|Journal of Computer Science and Technology
    J|B|JAMIA|Journal of the American Medical Informatics Association
    J|B|PLOS Computational Biology|PLOS Computational Biology
    J|B|The Computer Journal|The Computer Journal
    J|B|WWW|World Wide Web
    J|B|FCS|Frontiers of Computer Science
    J|C|BMC Bioinformatics|BMC Bioinformatics
    J|C|Cybernetics and Systems|Cybernetics and Systems
    J|C|IEEE Geoscience and Remote Sensing Letters|IEEE Geoscience and Remote Sensing Letters
    J|C|JBHI|IEEE Journal of Biomedical and Health Informatics
    J|C|TBD|IEEE Transactions on Big Data
    J|C|IET Intelligent Transport Systems|IET Intelligent Transport Systems
    J|C|JBI|Journal of Biomedical Informatics
    J|C|MedIA|Medical Image Analysis
    J|C|TII|IEEE Transactions on Industrial Informatics
    J|C|TCPS|ACM Transactions on Cyber-Physical Systems
    J|C|TOCE|ACM Transactions on Computing Education
    J|C|FITEE|Frontiers of Information Technology & Electronic Engineering
    J|C|TCSS|IEEE Transactions on Computational Social Systems
    J|C|IEEE Transactions on Reliability|IEEE Transactions on Reliability
    J|A|TODS|ACM Transactions on Database Systems
    J|A|TOIS|ACM Transactions on Information Systems
    J|A|TKDE|IEEE Transactions on Knowledge and Data Engineering
    J|A|VLDBJ|The VLDB Journal
    J|B|TKDD|ACM Transactions on Knowledge Discovery from Data
    J|B|TWEB|ACM Transactions on the Web
    J|B|AEI|Advanced Engineering Informatics
    J|B|DMKD|Data Mining and Knowledge Discovery
    J|B|EJIS|European Journal of Information Systems
    J|B|GeoInformatica|GeoInformatica
    J|B|IPM|Information Processing and Management
    J|B|Information Sciences|Information Sciences
    J|B|IS|Information Systems
    J|B|JASIST|Journal of the Association for Information Science and Technology
    J|B|JWS|Journal of Web Semantics
    J|B|KAIS|Knowledge and Information Systems
    J|C|DPD|Distributed and Parallel Databases
    J|C|I&M|Information & Management
    J|C|IPL|Information Processing Letters
    J|C|IR|Information Retrieval Journal
    J|C|IJCIS|International Journal of Cooperative Information Systems
    J|C|IJGIS|International Journal of Geographical Information Science
    J|C|IJKM|International Journal of Knowledge Management
    J|C|IJSWIS|International Journal on Semantic Web and Information Systems
    J|C|JCIS|Journal of Computer Information Systems
    J|C|JDM|Journal of Database Management
    J|C|JGITM|Journal of Global Information Technology Management
    J|C|JIIS|Journal of Intelligent Information Systems
    J|C|JSIS|The Journal of Strategic Information Systems
    J|B|DSE|Data Science and Engineering
    J|A|TOCHI|ACM Transactions on Computer-Human Interaction
    J|A|IJHCS|International Journal of Human-Computer Studies
    J|B|CSCW|Computer Supported Cooperative Work
    J|B|HCI|Human-Computer Interaction
    J|B|IEEE Transactions on Human-Machine Systems|IEEE Transactions on Human-Machine Systems
    J|B|IWC|Interacting with Computers
    J|B|IJHCI|International Journal of Human-Computer Interaction
    J|B|UMUAI|User Modeling and User-Adapted Interaction
    J|B|TSMC|IEEE Transactions on Systems, Man, and Cybernetics: Systems
    J|C|BIT|Behaviour & Information Technology
    J|C|PUC|Personal and Ubiquitous Computing
    J|C|PMC|Pervasive and Mobile Computing
    J|C|PACMHCI|Proceedings of the ACM on Human-Computer Interaction
    J|A|TDSC|IEEE Transactions on Dependable and Secure Computing
    J|A|TIFS|IEEE Transactions on Information Forensics and Security
    J|A|Journal of Cryptology|Journal of Cryptology
    J|B|TOPS|ACM Transactions on Privacy and Security
    J|B|Computers & Security|Computers & Security
    J|B|Designs, Codes and Cryptography|Designs, Codes and Cryptography
    J|B|JCS|Journal of Computer Security
    J|C|CLSR|Computer Law & Security Review
    J|C|EURASIP Journal on Information Security|EURASIP Journal on Information Security
    J|C|IET Information Security|IET Information Security
    J|C|IMCS|Information and Computer Security
    J|C|IJICS|International Journal of Information and Computer Security
    J|C|IJISP|International Journal of Information Security and Privacy
    J|C|JISA|Journal of Information Security and Applications
    J|C|SCN|Security and Communication Networks
    J|B|Cybersecurity|Cybersecurity
    J|A|TIT|IEEE Transactions on Information Theory
    J|A|IANDC|Information and Computation
    J|A|SICOMP|SIAM Journal on Computing
    J|B|TALG|ACM Transactions on Algorithms
    J|B|TOCL|ACM Transactions on Computational Logic
    J|B|TOMS|ACM Transactions on Mathematical Software
    J|B|Algorithmica|Algorithmica
    J|B|CC|Computational complexity
    J|B|FAC|Formal Aspects of Computing
    J|B|FMSD|Formal Methods in System Design
    J|B|INFORMS|INFORMS Journal on Computing
    J|B|JCSS|Journal of Computer and System Sciences
    J|B|JGO|Journal of Global Optimization
    J|B|JSC|Journal of Symbolic Computation
    J|B|MSCS|Mathematical Structures in Computer Science
    J|B|TCS|Theoretical Computer Science
    J|C|ACTA|Acta Informatica
    J|C|APAL|Annals of Pure and Applied Logic
    J|C|DAM|Discrete Applied Mathematics
    J|C|FUIN|Fundamenta Informaticae
    J|C|JCOMPLEXITY|Journal of Complexity
    J|C|LOGCOM|Journal of Logic and Computation
    J|C|JSL|The Journal of Symbolic Logic
    J|C|LMCS|Logical Methods in Computer Science
    J|C|SIDMA|SIAM Journal on Discrete Mathematics
    J|C|Theory of Computing Systems|Theory of Computing Systems
    J|A|TOPLAS|ACM Transactions on Programming Languages and Systems
    J|A|TOSEM|ACM Transactions on Software Engineering and Methodology
    J|A|TSE|IEEE Transactions on Software Engineering
    J|A|TSC|IEEE Transactions on Services Computing
    J|B|ASE|Automated Software Engineering
    J|B|ESE|Empirical Software Engineering
    J|B|IETS|IET Software
    J|B|IST|Information and Software Technology
    J|B|JFP|Journal of Functional Programming
    J|B|Journal of Software: Evolution and Process|Journal of Software: Evolution and Process
    J|B|JSS|Journal of Systems and Software
    J|B|RE|Requirements Engineering
    J|B|SCP|Science of Computer Programming
    J|B|SoSyM|Software and Systems Modeling
    J|B|STVR|Software Testing, Verification and Reliability
    J|B|SPE|Software: Practice and Experience
    J|C|CL|Computer Languages, Systems and Structures
    J|C|IJSEKE|International Journal of Software Engineering and Knowledge Engineering
    J|C|STTT|International Journal of Software Tools for Technology Transfer
    J|C|JLAMP|Journal of Logical and Algebraic Methods in Programming
    J|C|JWE|Journal of Web Engineering
    J|C|SOCA|Service Oriented Computing and Applications
    J|C|SQJ|Software Quality Journal
    J|C|TPLP|Theory and Practice of Logic Programming
    J|C|PACM PL|Proceedings of the ACM on Programming Languages
    J|C|TELO|ACM Transactions on Evolutionary Learning and Optimization
    J|C|JATS|ACM Journal on Autonomous Transportation Systems
    J|C|TIST|ACM Transactions on Intelligent Systems and Technology
    J|C|TORS|ACM Transactions on Recommender Systems
    J|C|VI|Visual Informatics
    J|C|VRIH|Virtual Reality & Intelligent Hardware
    J|B|CCF TPCI|CCF Transactions on Pervasive Computing and Interaction
    J|C|THRI|ACM Transactions on Human-Robot Interaction
    J|B|BCRA|Blockchain: Research and Applications
    J|C|HEALTH|ACM Transactions on Computing for Healthcare
    J|C|ACM DLT|ACM Distributed Ledger Technologies: Research and Practice
    J|C|TIOT|ACM Transactions on Internet of Things
    J|C|HCC|High-Confidence Computing
    J|C|TQC|ACM Transactions on Quantum Computing
    """

    /// CCF 目录里没有、但常见的会议和期刊。每行：类型||简称|全称|别名…
    static let extra = """
    C||CoRL|Conference on Robot Learning
    C||RSS|Robotics: Science and Systems|Robotics Science and Systems|Robotics: Science and Systems Conference
    C||HRI|ACM/IEEE International Conference on Human-Robot Interaction
    C||Humanoids|IEEE-RAS International Conference on Humanoid Robots
    C||RO-MAN|IEEE International Conference on Robot and Human Interactive Communication|IEEE International Symposium on Robot and Human Interactive Communication|ROMAN
    C||CASE|IEEE International Conference on Automation Science and Engineering
    C||ISRR|International Symposium of Robotics Research|International Symposium on Robotics Research
    C||ISER|International Symposium on Experimental Robotics
    C||WAFR|Workshop on the Algorithmic Foundations of Robotics
    C||ICAR|International Conference on Advanced Robotics
    C||RoboSoft|IEEE International Conference on Soft Robotics
    C||L4DC|Learning for Dynamics and Control Conference|Conference on Learning for Dynamics and Control
    C||IV|IEEE Intelligent Vehicles Symposium
    C||ITSC|IEEE International Conference on Intelligent Transportation Systems
    C||CDC|IEEE Conference on Decision and Control
    C||ACC|American Control Conference
    J||RA-L|IEEE Robotics and Automation Letters|RAL
    J||IJRR|The International Journal of Robotics Research
    J||T-Mech|IEEE/ASME Transactions on Mechatronics|TMECH|IEEE ASME Transactions on Mechatronics
    J||RAM|IEEE Robotics & Automation Magazine
    J||JFR|Journal of Field Robotics
    J||RAS|Robotics and Autonomous Systems
    J||AuRo|Autonomous Robots
    J||Science Robotics|Science Robotics
    J||T-FR|IEEE Transactions on Field Robotics
    J||T-IV|IEEE Transactions on Intelligent Vehicles
    J||T-CDS|IEEE Transactions on Cognitive and Developmental Systems
    J||T-AI|IEEE Transactions on Artificial Intelligence
    J||T-IE|IEEE Transactions on Industrial Electronics
    J||TAC|IEEE Transactions on Automatic Control
    C||COLM|Conference on Language Modeling
    C||MLSys|Conference on Machine Learning and Systems|Machine Learning and Systems
    C||CoLLAs|Conference on Lifelong Learning Agents
    C||CPAL|Conference on Parsimony and Learning
    C||LoG|Learning on Graphs Conference
    C||AutoML|International Conference on Automated Machine Learning
    C||RLC|Reinforcement Learning Conference
    C||SaTML|IEEE Conference on Secure and Trustworthy Machine Learning
    C||EACL|Conference of the European Chapter of the Association for Computational Linguistics|European Chapter of the Association for Computational Linguistics
    C||AACL|Asia-Pacific Chapter of the Association for Computational Linguistics|Conference of the Asia-Pacific Chapter of the Association for Computational Linguistics
    C||IJCNLP|International Joint Conference on Natural Language Processing
    C||LREC|International Conference on Language Resources and Evaluation
    C||SemEval|International Workshop on Semantic Evaluation
    C||WACV|IEEE/CVF Winter Conference on Applications of Computer Vision|Winter Conference on Applications of Computer Vision|Workshop on Applications of Computer Vision
    C||VISAPP|International Conference on Computer Vision Theory and Applications
    C||MIDL|Medical Imaging with Deep Learning|International Conference on Medical Imaging with Deep Learning
    C||ISBI|IEEE International Symposium on Biomedical Imaging
    C||SIGGRAPH Asia|ACM SIGGRAPH Conference and Exhibition on Computer Graphics and Interactive Techniques in Asia|SIGGRAPH Asia Conference Papers|SIGGRAPH Asia Conference
    C||ISMIR|International Society for Music Information Retrieval Conference
    C||MMSys|ACM Multimedia Systems Conference
    C||ICMLA|International Conference on Machine Learning and Applications
    C||ICMLC|International Conference on Machine Learning and Computing
    J||IMWUT|Proceedings of the ACM on Interactive, Mobile, Wearable and Ubiquitous Technologies
    J||TMLR|Transactions on Machine Learning Research
    J||DMLR|Journal of Data-centric Machine Learning Research
    J||Nature|Nature
    J||Science|Science
    J||Cell|Cell
    J||PNAS|Proceedings of the National Academy of Sciences|Proceedings of the National Academy of Sciences of the United States of America
    J||Nature MI|Nature Machine Intelligence
    J||Nature Comms|Nature Communications
    J||Nature Methods|Nature Methods
    J||Nature Medicine|Nature Medicine
    J||Nature Biotech|Nature Biotechnology
    J||Nature Comp. Sci.|Nature Computational Science
    J||Science Advances|Science Advances
    J||Scientific Reports|Scientific Reports
    J||Scientific Data|Scientific Data
    J||Patterns|Patterns
    J||IEEE Access|IEEE Access
    J||Sensors|Sensors
    J||Information Fusion|Information Fusion
    """

    /// 同一会议 / 期刊的其他写法
    static let aliases: [String: [String]] = [
        "CVPR": ["Conference on Computer Vision and Pattern Recognition", "Computer Society Conference on Computer Vision and Pattern Recognition"],
        "NeurIPS": ["NIPS", "Neural Information Processing Systems", "Advances in Neural Information Processing Systems"],
        "KDD": ["SIGKDD", "SIGKDD Conference on Knowledge Discovery and Data Mining", "SIGKDD International Conference on Knowledge Discovery and Data Mining"],
        "ACM MM": ["MM", "ACMMM", "ACM Multimedia", "Multimedia Conference"],
        "WWW": ["TheWebConf", "WebConf", "ACM Web Conference", "World Wide Web Conference", "International World Wide Web Conference", "International Conference on World Wide Web", "ACM on Web Conference"],
        "SIGGRAPH": ["SIGGRAPH Conference", "SIGGRAPH Conference Papers", "SIGGRAPH Conference Proceedings", "Special Interest Group on Computer Graphics and Interactive Techniques Conference"],
        "IEEE VIS": ["VIS", "IEEE Visualization", "IEEE Visualization and Visual Analytics"],
        "VR": ["IEEE VR", "IEEE Virtual Reality"],
        "S&P": ["IEEE S&P", "IEEE SP", "Oakland"],
        "VLDB": ["PVLDB", "VLDB Endowment", "Proceedings of the VLDB Endowment", "Very Large Data Bases"],
        "IROS": ["IEEE/RSJ International Conference on Intelligent Robots and Systems", "Intelligent Robots and Systems"],
        "ICRA": ["International Conference on Robotics and Automation"],
        "MICCAI": ["Medical Image Computing and Computer Assisted Intervention", "International Conference on Medical Image Computing and Computer Assisted Intervention"],
        "ECML-PKDD": ["ECML PKDD", "ECMLPKDD", "Joint European Conference on Machine Learning and Knowledge Discovery in Databases", "Machine Learning and Knowledge Discovery in Databases"],
        "CHI": ["CHI Conference on Human Factors in Computing Systems", "Conference on Human Factors in Computing Systems"],
        "AAMAS": ["International Conference on Autonomous Agents and Multiagent Systems"],
        "COLT": ["Conference on Learning Theory"],
        "SC": ["International Conference for High Performance Computing, Networking, Storage and Analysis"],
        "CCS": ["SIGSAC Conference on Computer and Communications Security", "Conference on Computer and Communications Security"],
        "NAACL": ["Conference of the North American Chapter of the Association for Computational Linguistics", "Conference of the Nations of the Americas Chapter of the Association for Computational Linguistics"],
        "EMNLP": ["Empirical Methods in Natural Language Processing"],
        "IJCAI": ["International Joint Conferences on Artificial Intelligence"],
        "INTERSPEECH": ["Interspeech"],
        "USENIX Security": ["USENIX Security Symposium", "USENIX Sec"],
        "UAI": ["Conference on Uncertainty in Artificial Intelligence"],
        "TPAMI": ["PAMI", "T-PAMI", "IEEE Trans. Pattern Anal. Mach. Intell."],
        "TOG": ["ACM TOG", "ACM Trans. Graph."],
        "T-RO": ["TRO"],
        "T-ASE": ["TASE"],
        "T-ITS": ["TITS"],
        "TIP": ["T-IP"],
        "TMM": ["T-MM"],
        "TCSVT": ["T-CSVT"],
        "TNNLS": ["T-NNLS"],
        "TKDE": ["T-KDE"],
        "TVCG": ["T-VCG"],
        "TASLP": ["IEEE/ACM Transactions on Audio, Speech and Language Processing"],
        "TON": ["IEEE/ACM Transactions on Networking"],
        "USENIX ATC": ["USENIX Annual Technical Conference"],
    ]

    /// 备注里直接写的简称：分号分隔，= 后是其他写法；带 ! 的容易和普通词混淆，要有年份或“accepted”才算
    static let written = """
    CVPR=Cvpr; ICCV; ECCV; WACV; BMVC; ACCV; 3DV; ICPR; ICIP; ICDAR; VISAPP; MIDL; ISBI; MICCAI
    NeurIPS=NIPS,NeurIPs,Neurips,NEURIPS,NeurlPS; ICML; ICLR; AAAI; IJCAI; AISTATS; UAI; COLT; ACML; COLM; MLSys=MLSYS; L4DC; CoLLAs=COLLAs; CPAL; RLC!; LoG!; AutoML!; SaTML=SATML; ECAI; AAMAS; ICAPS; IJCNN; ICANN
    TMLR; JMLR; TPAMI=T-PAMI,PAMI; IJCV; TIP!; TMM!; TCSVT=T-CSVT; TNNLS; TKDE; JAIR; DMLR
    ACL!; EMNLP; NAACL; EACL; AACL; COLING=Coling; CoNLL=CONLL; TACL; LREC; IJCNLP; SemEval; INTERSPEECH=Interspeech,InterSpeech; ICASSP; ASRU; SLT!; ISMIR; NLPCC
    KDD=SIGKDD; WWW!=TheWebConf,WebConf,The Web Conference; SIGIR; WSDM; CIKM; ICDM; RecSys=RECSYS; SIGMOD; VLDB=PVLDB; ICDE; ECIR; PAKDD; ECML-PKDD=ECML PKDD,ECML/PKDD
    ICRA; IROS; RSS!; CoRL=CORL,Corl; HRI!; Humanoids=HUMANOIDS; RO-MAN=ROMAN; ISRR; ISER; WAFR; ICAR!; RoboSoft; CASE!; RA-L=RAL,RA-Letters; T-RO=TRO; IJRR; T-ASE=TASE; T-ITS=TITS; T-Mech=TMECH,T-MECH; T-IV=TIV; ITSC; CDC!; ACC!
    SIGGRAPH Asia=SIGGRAPH ASIA,Siggraph Asia,SIGGRAPHAsia; SIGGRAPH=Siggraph; TOG!=ToG,ACM TOG; TVCG; Eurographics=EUROGRAPHICS; EuroVis; SGP!; SCA!; IEEE VIS; VR!=IEEE VR; ISMAR; PacificVis; ACM MM=ACMMM,ACM Multimedia,MM!; ICME; ICMR; MMM!; MMSys
    CHI!; UIST; CSCW; IUI!; UbiComp=Ubicomp; IMWUT; ICMI!
    OSDI; SOSP; NSDI; ASPLOS; ISCA!; MICRO!; HPCA; SC!; PPoPP=PPOPP; EuroSys=EUROSYS; USENIX ATC=ATC; FAST!; DAC!; ICCAD; DATE!; FPGA!; IPDPS; SIGMETRICS; SIGCOMM; INFOCOM; MobiCom=MOBICOM,Mobicom; MobiSys; SenSys; MobiHoc
    USENIX Security=USENIX Sec; NDSS; S&P!=IEEE S&P; CCS!; CRYPTO!; EUROCRYPT=Eurocrypt; ASIACRYPT=Asiacrypt; EuroS&P; AsiaCCS=ASIACCS
    ICSE; FSE!; ASE!; ISSTA; PLDI; POPL; OOPSLA; STOC; FOCS; SODA!; LICS!; CAV!; ICALP; SoCG; CC!
    """
}
